#!/usr/bin/env bash
# Copies the upstream attestations of an image index and of its platform
# images to the mirror, but only those signed with an upstream key.
#
# Attestations are OCI referrers, and anyone who can push to the upstream
# repository can attach one to an image without changing its digest.
# `regctl image copy --referrers` would copy all of them. Here every referrer
# is checked by itself: it must be a manifest with one Sigstore bundle and
# nothing else, and the bundle must verify with a key for the digest it is
# attached to. What is uploaded is the content that was checked.
#
# Anything else is left behind with a warning. If something can't be read, the
# script goes on with the rest and fails at the end, so that the workflow can
# repeat it; attestations the mirror has already are skipped then. Whether the
# mirrored image has what it needs is for the workflow to verify afterwards.
#
# The image must be on the mirror already.
#
# Exit codes: 0 done, 1 something can't be read or uploaded, 2 usage error or
# no keys.
set -euo pipefail

if [ $# -lt 2 ] || [ $# -gt 3 ] || [[ ! "$1" =~ @sha256:[0-9a-f]{64}$ ]]; then
  echo "Usage: copy-attestations.sh <source>@<digest> <mirror repository> [keys directory]" >&2
  exit 2
fi
SOURCE="${1%@*}"
DIGEST="${1##*@}"
MIRROR="$2"
KEYS_DIR="${3:-policy/keys}"
BUNDLE_TYPE="application/vnd.dev.sigstore.bundle.v0.3+json"
EMPTY_DIGEST="sha256:44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a"  # of {}
MAX_BUNDLE_SIZE=10000000  # The largest today has under 1 MB.
MAX_COPIED=10             # Per image; upstream attaches one today.
MAX_CANDIDATES=100        # Per image, whether they verify or not

shopt -s nullglob
KEYS=("$KEYS_DIR"/*.pub)
if [ ${#KEYS[@]} -eq 0 ]; then
  echo "No upstream keys (*.pub) in $KEYS_DIR" >&2
  exit 2
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Writes "<digest> <artifact type>" of every referrer, "-" without a type.
# The type is free text, so whitespace in it must not start another line.
referrers() { # referrers <repository> <subject digest>
  regctl artifact list "$1@$2" --format '{{json .}}' > "$WORK/list" || return 1
  jq -r '.descriptors[]? | "\(.digest) \(.artifactType // "" | gsub("\\s"; "_") | if . == "" then "-" else . end)"' "$WORK/list"
}

# True if the file is the compact form of its JSON. jq keeps only the last of
# two fields with the same name; regctl and others may read both.
compact() { # compact <file>
  jq -cj . "$1" 2> /dev/null | cmp -s - "$1"
}

# Prints the digest and size of the bundle, if the manifest has exactly the
# form cosign writes. The manifest isn't signed, so nothing else may be in it.
bundle_blob() { # bundle_blob <manifest file> <subject digest>
  compact "$1" || return 1
  jq -er --arg type "$BUNDLE_TYPE" --arg empty "$EMPTY_DIGEST" --arg subject "$2" --argjson max "$MAX_BUNDLE_SIZE" '
    def only($allowed): type == "object" and (keys - $allowed) == [];
    select(only(["schemaVersion", "mediaType", "artifactType", "config", "layers", "subject", "annotations"])
      and .schemaVersion == 2
      and .mediaType == "application/vnd.oci.image.manifest.v1+json"
      and .artifactType == $type
      and (.config | only(["mediaType", "size", "digest", "artifactType"])
        and .mediaType == "application/vnd.oci.empty.v1+json" and .size == 2 and .digest == $empty
        and (.artifactType == null or .artifactType == $type))
      and (.subject | only(["mediaType", "size", "digest"]) and .digest == $subject
        and (.size | type) == "number"
        and (.mediaType | IN("application/vnd.oci.image.index.v1+json", "application/vnd.oci.image.manifest.v1+json")))
      and (.annotations | only(["dev.sigstore.bundle.content", "dev.sigstore.bundle.predicateType", "org.opencontainers.image.created"])
        and .["dev.sigstore.bundle.content"] == "dsse-envelope"
        and (.["org.opencontainers.image.created"] | strings | test("^[0-9TZ:.+-]{1,40}\\z")))
      and (.layers | length) == 1)
    | .layers[0]
    | select(only(["mediaType", "size", "digest"]) and .mediaType == $type
      and (.size | type) == "number" and .size > 0 and .size <= $max
      and (.digest | strings | test("^sha256:[0-9a-f]{64}\\z")))
    | "\(.digest) \(.size)"' "$1" 2> /dev/null
}

# Reads no more than the size in the manifest, whatever the registry sends
get_blob() { # get_blob <digest> <size>
  regctl blob get "$SOURCE" "$1" | head -c "$2"
}

# Prints the kind of attestation, if the bundle verifies. Any kind is fine,
# but the annotation must name the same one. The signature covers only the
# payload, so the rest must have exactly the form cosign writes.
verifies() { # verifies <bundle file> <subject digest> <manifest file>
  local type key
  # cosign's JSON library adds a space after commas in some builds, but no
  # value in a bundle has a space.
  tr -d ' ' < "$1" > "$WORK/nospace"
  compact "$WORK/nospace" || return 1
  [ $(($(wc -c < "$1") - $(wc -c < "$WORK/nospace"))) -le 20 ] || return 1
  jq -e --arg type "$BUNDLE_TYPE" '
    keys == ["dsseEnvelope", "mediaType", "verificationMaterial"]
    and .mediaType == $type
    and (.verificationMaterial | keys == ["publicKey"]
      and (.publicKey | keys == ["hint"] and (.hint | test("^[A-Za-z0-9+/]{43}=\\z"))))
    and (.dsseEnvelope | keys == ["payload", "payloadType", "signatures"]
      and .payloadType == "application/vnd.in-toto+json"
      and (.signatures | length == 1 and (.[0] | keys == ["sig"] and (.sig | test("^[A-Za-z0-9+/]{1,2000}=*\\z")))))
    ' "$1" > /dev/null 2>&1 || return 1
  type="$(jq -er '.dsseEnvelope.payload | @base64d | fromjson | .predicateType | strings' "$1" 2> /dev/null)" || return 1
  [ "$type" = "$(jq -r '.annotations["dev.sigstore.bundle.predicateType"]' "$3")" ] || return 1
  for key in "${KEYS[@]}"; do
    if cosign verify-blob-attestation --key "$key" --insecure-ignore-tlog --bundle "$1" \
        --type "$type" --digestAlg sha256 --digest "${2#sha256:}" > /dev/null 2>&1; then
      echo "$type"
      return 0
    fi
  done
  return 1
}

# Also repairs blobs the mirror has lost, so it runs for every attestation.
upload_blobs() { # upload_blobs <bundle digest>
  printf '{}' | regctl blob put "$MIRROR" --digest "$EMPTY_DIGEST" > /dev/null \
    && regctl blob put "$MIRROR" --digest "$1" < "$WORK/bundle" > /dev/null
}

regctl manifest get "$SOURCE@$DIGEST" --format raw-body > "$WORK/index"
PLATFORMS="$(jq -r '.manifests[]?.digest' "$WORK/index")"

FAILED=0
for subject in "$DIGEST" $PLATFORMS; do
  if ! UPSTREAM="$(referrers "$SOURCE" "$subject")" || ! PRESENT="$(referrers "$MIRROR" "$subject")"; then
    echo "::warning::Can't list the attestations of $subject"
    FAILED=1
    continue
  fi
  # When a registry answers with an error, regctl reads an older kind of list
  # instead, which is outdated or missing upstream, and reports no failure.
  if ! grep -qF " $BUNDLE_TYPE" <<< "$UPSTREAM"; then
    echo "::warning::Upstream lists no attestation of $subject"
    FAILED=1
  fi
  CANDIDATES=0
  COPIED=0
  SEEN=""
  while read -r digest type; do
    [ -n "$digest" ] || continue
    # Upstream's registry lists the platform images as referrers of the index.
    if grep -qxF "$digest" <<< "$PLATFORMS"; then continue; fi
    skip() { echo "::warning::Not copied: referrer $digest of $subject $1"; }
    if [ "$type" != "$BUNDLE_TYPE" ]; then
      skip "is no Sigstore bundle ($type)"
      continue
    fi
    CANDIDATES=$((CANDIDATES + 1))
    if [ "$CANDIDATES" -gt "$MAX_CANDIDATES" ] || [ "$COPIED" -ge "$MAX_COPIED" ]; then
      echo "::warning::Too many bundles attached to $subject; the rest is not copied"
      FAILED=1
      break
    fi
    if ! regctl manifest get "$SOURCE@$digest" --format raw-body > "$WORK/manifest"; then
      skip "can't be read"
      FAILED=1
      continue
    fi
    if ! found="$(bundle_blob "$WORK/manifest" "$subject")"; then
      skip "has an unexpected form"
      continue
    fi
    read -r blob size <<< "$found"
    if [[ "$SEEN" == *"$blob"* ]]; then
      skip "repeats a bundle"
      continue
    fi
    if ! get_blob "$blob" "$size" > "$WORK/bundle" \
      || [ "sha256:$(sha256sum < "$WORK/bundle" | cut -d ' ' -f 1)" != "$blob" ]; then
      skip "has a bundle that can't be read"
      FAILED=1
      continue
    fi
    if ! predicate="$(verifies "$WORK/bundle" "$subject" "$WORK/manifest")"; then
      skip "verifies with no upstream key"
      continue
    fi
    SEEN+=" $blob"
    COPIED=$((COPIED + 1))
    if ! upload_blobs "$blob"; then
      skip "can't be uploaded"
      FAILED=1
      continue
    fi
    if grep -qF "$digest " <<< "$PRESENT" && regctl manifest head "$MIRROR@$digest" > /dev/null 2>&1; then
      echo "Already on the mirror: $digest of $subject ($predicate)"
      continue
    fi
    # Also adds the attestation to the referrers list
    if ! regctl manifest put "$MIRROR@$digest" \
      --content-type application/vnd.oci.image.manifest.v1+json < "$WORK/manifest" > /dev/null; then
      skip "can't be uploaded"
      FAILED=1
      continue
    fi
    echo "Copied: $digest of $subject ($predicate)"
  done <<< "$UPSTREAM"
done
exit "$FAILED"
