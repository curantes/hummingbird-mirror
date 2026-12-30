#!/usr/bin/env bash
# Copies the upstream signatures of an image index to the mirror, but only
# those that verify with an upstream key.
#
# cosign stores them under the tag `sha256-<digest>.sig`, one layer for each
# signed name. Anyone who can push to the upstream repository can change that
# tag, add layers or annotations, or even make it a referrer of the image.
# `cosign verify` accepts it as long as one signature is valid. So the tag
# isn't copied: this script writes a new one with only the layers that verify
# for the image's digest. If all of them do, it is identical to upstream's.
#
# The transparency log entry of a signature is copied when it is for this
# signature and key. The log's own signature on it can't be verified, because
# upstream's log isn't public.
#
# Exit codes: 0 copied, 1 no valid signature, or something can't be read or
# uploaded, 2 usage error or no keys.
set -euo pipefail

if [ $# -lt 2 ] || [ $# -gt 3 ] || [[ ! "$1" =~ @sha256:[0-9a-f]{64}$ ]]; then
  echo "Usage: copy-signature.sh <source>@<digest> <mirror repository> [keys directory]" >&2
  exit 2
fi
SOURCE="${1%@*}"
DIGEST="${1##*@}"
MIRROR="$2"
KEYS_DIR="${3:-policy/keys}"
TAG="sha256-${DIGEST#sha256:}.sig"
MAX_LAYERS=500  # Upstream has up to 12 today.

shopt -s nullglob
KEYS=("$KEYS_DIR"/*.pub)
if [ ${#KEYS[@]} -eq 0 ]; then
  echo "No upstream keys (*.pub) in $KEYS_DIR" >&2
  exit 2
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

sha256() { echo "sha256:$(sha256sum < "$1" | cut -d ' ' -f 1)"; }

# Sets KEY to the key that verifies the signature.
verifies() { # verifies <payload file> <signature file>
  [ "$(jq -r '.critical.image["docker-manifest-digest"]' "$1" 2> /dev/null)" = "$DIGEST" ] || return 1
  for KEY in "${KEYS[@]}"; do
    # The older format has no bundle; see verify-upstream.sh.
    cosign verify-blob --key "$KEY" --insecure-ignore-tlog --new-bundle-format=false \
      --signature "$2" "$1" > /dev/null 2>&1 && return 0
  done
  return 1
}

regctl manifest get "$SOURCE:$TAG" --format raw-body > "$WORK/upstream"
# Each layer as cosign writes it, without any other field
jq -c --argjson max "$MAX_LAYERS" '
  def base64: type == "string" and test("^[A-Za-z0-9+/]+=*\\z");
  .layers[:$max][]
  | select(.mediaType == "application/vnd.dev.cosign.simplesigning.v1+json"
      and (.digest | test("^sha256:[0-9a-f]{64}\\z"))
      and (.size | type) == "number" and .size > 0 and .size < 10000
      and (.annotations["dev.cosignproject.cosign/signature"] | base64))
  | (.annotations["dev.sigstore.cosign/bundle"] // "null" | fromjson? // null) as $log
  | {mediaType, size, digest, annotations: (
      {"dev.cosignproject.cosign/signature": .annotations["dev.cosignproject.cosign/signature"]}
      + if ($log | type) == "object"
          and ($log | keys) == ["Payload", "SignedEntryTimestamp"]
          and ($log.SignedEntryTimestamp | base64 and length <= 200)
          and ($log.Payload | type) == "object"
          and ($log.Payload | keys) == ["body", "integratedTime", "logID", "logIndex"]
          and ($log.Payload.body | base64)
          and ($log.Payload.integratedTime | type) == "number"
          and ($log.Payload.logIndex | type) == "number"
          and ($log.Payload.logID | type == "string" and test("^[0-9a-f]{64}\\z"))
        then {"dev.sigstore.cosign/bundle": ($log | tojson)}
        else {} end)}' "$WORK/upstream" > "$WORK/candidates"

: > "$WORK/layers"
while read -r layer; do
  digest="$(jq -r '.digest' <<< "$layer")"
  regctl blob get "$SOURCE" "$digest" | head -c "$(jq -r '.size' <<< "$layer")" > "$WORK/payload"
  jq -j '.annotations["dev.cosignproject.cosign/signature"]' <<< "$layer" > "$WORK/signature"
  if [ "$(sha256 "$WORK/payload")" != "$digest" ] || ! verifies "$WORK/payload" "$WORK/signature"; then
    continue
  fi
  regctl blob put "$MIRROR" --digest "$digest" < "$WORK/payload" > /dev/null
  # Keep the log entry only if it says what cosign sends to the log.
  jq -c --rawfile key "$KEY" '
    ({apiVersion: "0.0.1", kind: "hashedrekord", spec: {
        data: {hash: {algorithm: "sha256", value: (.digest | ltrimstr("sha256:"))}},
        signature: {content: .annotations["dev.cosignproject.cosign/signature"], publicKey: {content: ($key | @base64)}}
      }} | tojson | @base64) as $body
    | if (.annotations["dev.sigstore.cosign/bundle"] // "null" | fromjson | .Payload?.body?) == $body then .
      else del(.annotations["dev.sigstore.cosign/bundle"]) end' <<< "$layer" >> "$WORK/layers"
done < "$WORK/candidates"

COPIED="$(wc -l < "$WORK/layers")"
TOTAL="$(jq '.layers | length' "$WORK/upstream")"
if [ "$COPIED" -eq 0 ]; then
  echo "No signature of $DIGEST in $SOURCE:$TAG verifies with an upstream key" >&2
  exit 1
fi

# The config cosign writes: empty except for the list of layers
jq -scj '{architecture: "", created: "0001-01-01T00:00:00Z",
    history: map({created: "0001-01-01T00:00:00Z"}), os: "",
    rootfs: {type: "layers", diff_ids: map(.digest)}, config: {}}' "$WORK/layers" > "$WORK/config"
CONFIG_DIGEST="$(sha256 "$WORK/config")"
jq -scj --arg digest "$CONFIG_DIGEST" --argjson size "$(wc -c < "$WORK/config")" '{
    schemaVersion: 2, mediaType: "application/vnd.oci.image.manifest.v1+json",
    config: {mediaType: "application/vnd.oci.image.config.v1+json", size: $size, digest: $digest},
    layers: .}' "$WORK/layers" > "$WORK/manifest"
regctl blob put "$MIRROR" --digest "$CONFIG_DIGEST" < "$WORK/config" > /dev/null
regctl manifest put "$MIRROR:$TAG" \
  --content-type application/vnd.oci.image.manifest.v1+json < "$WORK/manifest" > /dev/null

if cmp -s "$WORK/manifest" "$WORK/upstream"; then
  echo "Copied $COPIED signatures of $DIGEST, identical to upstream"
else
  echo "::warning::Copied $COPIED of $TOTAL signatures of $DIGEST; the upstream tag has content that doesn't verify or isn't in cosign's usual form"
fi
