#!/usr/bin/env bash
# Tests for copy-attestations.sh with stubs for regctl and cosign.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../copy-attestations.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# The stub registry is a directory per repository: lists/<subject>,
# manifests/<digest> and blobs/<digest>. Requests like $BROKEN fail.
# Blobs are named by their real digest, because the script checks it.
mkdir "$WORK/bin" "$WORK/keys"
cat > "$WORK/bin/regctl" <<'STUB'
#!/usr/bin/env bash
repo="${3%@*}" digest="${3##*@}"
if [ -n "$BROKEN" ] && [[ "$*" == "$BROKEN"* ]]; then echo "request failed [http 500]" >&2; exit 1; fi
case "$1 $2" in
  "artifact list") cat "$REGISTRY/$repo/lists/$digest" 2> /dev/null || echo '{"descriptors":[]}' ;;
  "manifest get" | "manifest head") cat "$REGISTRY/$repo/manifests/$digest" ;;
  "blob get") cat "$REGISTRY/$repo/blobs/$4" ;;
  "blob put") cat > "$REGISTRY/$repo/blobs/$5" ;;
  "manifest put") cat > "$REGISTRY/$repo/manifests/$digest"; echo "$digest" >> "$PUT" ;;
  *) echo "unexpected: $*" >&2; exit 1 ;;
esac
STUB
# A bundle "verifies" when it names the key and the digest it was signed for.
cat > "$WORK/bin/cosign" <<'STUB'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
  case "$1" in
    --key) key="$2" ;;
    --bundle) bundle="$2" ;;
    --digest) digest="$2" ;;
  esac
  shift
done
[ "$(jq -r '.dsseEnvelope.payload | @base64d | fromjson | .key + " " + .for' "$bundle")" = "$(basename "$key") sha256:$digest" ]
STUB
chmod +x "$WORK/bin/regctl" "$WORK/bin/cosign"
touch "$WORK/keys/a.pub" "$WORK/keys/b.pub"
export PATH="$WORK/bin:$PATH" REGISTRY="$WORK/registry" PUT="$WORK/put" BROKEN=""

BUNDLE="application/vnd.dev.sigstore.bundle.v0.3+json"
EMPTY="sha256:44136fa355b3678a1146ad16f7e8649e94fb4fc21fe77e8310c060f61caaff8a"
id() { printf 'sha256:%064d' "$1"; }
INDEX="$(id 1)"
AMD64="$(id 2)"
ARM64="$(id 3)"

reset() {
  rm -rf "$REGISTRY"
  mkdir -p "$REGISTRY"/{up,mirror}/{lists,manifests,blobs}
  : > "$PUT"
  BROKEN=""
  jq -n --arg a "$AMD64" --arg b "$ARM64" '{manifests: [{digest: $a}, {digest: $b}]}' > "$REGISTRY/up/manifests/$INDEX"
}
list() { # list <repository> <subject> <digest> [artifact type]
  local file="$REGISTRY/$1/lists/$2"
  [ -f "$file" ] || echo '{"descriptors":[]}' > "$file"
  jq --arg d "$3" --arg t "${4:-}" '.descriptors += [{digest: $d} + (if $t == "" then {} else {artifactType: $t} end)]' "$file" > "$file.new"
  mv "$file.new" "$file"
}
# attach <number> <subject> <key> <signed digest> [jq filter for the manifest]
#   [jq filter for the bundle]
attach() {
  local digest blob file="$WORK/bundle"
  digest="$(id "$1")"
  list up "$2" "$digest" "$BUNDLE"
  jq -n --arg key "$3" --arg for "$4" --arg n "$1" \
    '{mediaType: "application/vnd.dev.sigstore.bundle.v0.3+json",
      verificationMaterial: {publicKey: {hint: "up0mNQ14iTog8zfiFToRMQi/zwZAha+u5g1EbmNAVXY="}},
      dsseEnvelope: {
        payload: ({predicateType: "https://spdx.dev/Document", key: $key, for: $for, n: $n} | @json | @base64),
        payloadType: "application/vnd.in-toto+json",
        signatures: [{sig: "c2ln"}]
      }}' | jq -cj "${6:-.}" > "$file"
  if [ -n "${SED:-}" ]; then sed -i "$SED" "$file"; fi
  blob="sha256:$(sha256sum < "$file" | cut -d ' ' -f 1)"
  jq -n --arg t "$BUNDLE" --arg e "$EMPTY" --arg s "$2" --arg b "$blob" --argjson size "$(wc -c < "$file")" '{
      schemaVersion: 2,
      mediaType: "application/vnd.oci.image.manifest.v1+json",
      artifactType: $t,
      config: {mediaType: "application/vnd.oci.empty.v1+json", size: 2, digest: $e, artifactType: $t},
      layers: [{mediaType: $t, size: $size, digest: $b}],
      annotations: {
        "dev.sigstore.bundle.content": "dsse-envelope",
        "dev.sigstore.bundle.predicateType": "https://spdx.dev/Document",
        "org.opencontainers.image.created": "2026-12-27T20:03:58Z"
      },
      subject: {mediaType: "application/vnd.oci.image.index.v1+json", size: 696, digest: $s}
    }' | jq -cj "${5:-.}" > "$REGISTRY/up/manifests/$digest"
  mv "$file" "$REGISTRY/up/blobs/$blob"
}

FAILED=0
CASES=0
# check <description> <expected exit code> <expected number of warnings> [copied digest...]
check() {
  local desc="$1" want="$2" warnings="$3" got copied
  shift 3
  CASES=$((CASES + 1))
  "$SCRIPT" "up@$INDEX" mirror "$WORK/keys" > "$WORK/out" 2> "$WORK/err"
  got=$?
  copied="$(sort "$PUT" | paste -sd ' ')"
  if [ "$got" -eq "$want" ] && [ "$copied" = "$*" ] && [ "$(grep -c '^::warning::' "$WORK/out")" -eq "$warnings" ]; then
    echo "ok   - $desc"
  else
    echo "FAIL - $desc: exit code $got, expected $want; copied '$copied', expected '$*'; expected $warnings warning(s)"
    sed 's/^/       /' "$WORK/out" "$WORK/err"
    FAILED=$((FAILED + 1))
  fi
}

reset
attach 11 "$INDEX" a.pub "$INDEX"
attach 12 "$AMD64" b.pub "$AMD64"
attach 13 "$ARM64" a.pub "$ARM64"
check "copies signed attestations of the index and the platform images" 0 0 "$(id 11)" "$(id 12)" "$(id 13)"
CASES=$((CASES + 1))
BLOB="$(jq -r '.layers[0].digest' "$REGISTRY/up/manifests/$(id 11)")"
if cmp -s "$REGISTRY/up/manifests/$(id 11)" "$REGISTRY/mirror/manifests/$(id 11)" \
  && cmp -s "$REGISTRY/up/blobs/$BLOB" "$REGISTRY/mirror/blobs/$BLOB"; then
  echo "ok   - uploads the content unchanged"
else
  echo "FAIL - uploads the content unchanged"
  FAILED=$((FAILED + 1))
fi

# From here on, the platform images have one attestation each on the mirror
# already, so only the index matters.
base() {
  local n=12 platform
  reset
  for platform in "$AMD64" "$ARM64"; do
    attach "$n" "$platform" a.pub "$platform"
    list mirror "$platform" "$(id "$n")" "$BUNDLE"
    cp "$REGISTRY/up/manifests/$(id "$n")" "$REGISTRY/mirror/manifests/"
    n=$((n + 1))
  done
}

base
attach 11 "$INDEX" a.pub "$INDEX"
attach 21 "$INDEX" other.pub "$INDEX"
check "leaves an attestation signed with another key" 0 1 "$(id 11)"

base
attach 11 "$INDEX" a.pub "$(id 9)"
check "leaves an attestation signed for another image" 0 1

# A genuine bundle in a manifest that carries something else as well
while IFS='|' read -r desc filter; do
  base
  attach 11 "$INDEX" a.pub "$INDEX" "$filter"
  check "leaves a signed attestation with $desc" 0 1
done << 'CASES'
an extra layer|.layers += .layers
another config|.config.digest = "sha256:x"
data in the config|.config.data = "e30="
a URL in the layer|.layers[0].urls = ["https://example.test"]
another annotation|.annotations.note = "x"
text as the creation time|.annotations["org.opencontainers.image.created"] = "see example.test"
a line break after the creation time|.annotations["org.opencontainers.image.created"] += "\n"
an annotation for another kind|.annotations["dev.sigstore.bundle.predicateType"] = "https://slsa.dev/provenance/v1"
an unknown field|.note = "x"
another subject|.subject.digest = "sha256:x"
an oversized bundle|.layers[0].size = 10000001
CASES

base
list up "$INDEX" "$(id 11)" "application/spdx+json"
list up "$INDEX" "$(id 21)"
check "leaves referrers that are no Sigstore bundles" 1 3

base
list up "$INDEX" "$(id 11)" "$(printf 'x\n%s %s' "$(id 21)" "$BUNDLE")"
check "keeps an artifact type with a line break on one line" 1 2

base
attach 11 "$INDEX" a.pub "$INDEX"
list up "$INDEX" "$AMD64"
list up "$INDEX" "$ARM64"
check "ignores platform images listed as referrers" 0 0 "$(id 11)"

base
attach 11 "$INDEX" a.pub "$INDEX"
list mirror "$INDEX" "$(id 11)" "$BUNDLE"
cp "$REGISTRY/up/manifests/$(id 11)" "$REGISTRY/mirror/manifests/"
check "skips an attestation that is on the mirror" 0 0

base
attach 11 "$INDEX" other.pub "$INDEX"
list mirror "$INDEX" "$(id 11)" "$BUNDLE"
cp "$REGISTRY/up/manifests/$(id 11)" "$REGISTRY/mirror/manifests/"
check "warns about an unsigned one that is on the mirror" 0 1

base
attach 11 "$INDEX" a.pub "$INDEX"
cp "$REGISTRY/up/manifests/$(id 11)" "$REGISTRY/mirror/manifests/"
check "copies again when the mirror's list lacks the attestation" 0 0 "$(id 11)"

base
attach 11 "$INDEX" a.pub "$INDEX"
list mirror "$INDEX" "$(id 11)" "$BUNDLE"
check "copies again when only the mirror's list has the attestation" 0 0 "$(id 11)"

base
attach 11 "$INDEX" a.pub "$INDEX"
rm "$REGISTRY/up/lists/$AMD64"
check "fails when a platform image has no attestation, but copies the rest" 1 1 "$(id 11)"

base
list up "$INDEX" "$(id 10)" "$BUNDLE"
attach 11 "$INDEX" a.pub "$INDEX"
check "fails when a referrer can't be read, but copies the rest" 1 1 "$(id 11)"

base
attach 11 "$INDEX" a.pub "$INDEX"
rm "$REGISTRY/up/blobs/$(jq -r '.layers[0].digest' "$REGISTRY/up/manifests/$(id 11)")"
check "fails when a bundle can't be read" 1 1

base
attach 11 "$INDEX" a.pub "$INDEX" '.layers[0].size -= 1'
check "fails when a bundle is larger than stated" 1 1

base
attach 11 "$INDEX" a.pub "$INDEX"
sed -i 's/^{/{"annotations":{"note":"x"},/' "$REGISTRY/up/manifests/$(id 11)"
check "leaves a manifest with a repeated field" 0 1

while IFS='|' read -r desc filter; do
  base
  attach 11 "$INDEX" a.pub "$INDEX" . "$filter"
  check "leaves a signed bundle with $desc" 0 1
done << 'CASES'
text as the key hint|.verificationMaterial.publicKey.hint = "see example.test"
an unknown field|.note = "x"
a second signature|.dsseEnvelope.signatures += [{sig: "x"}]
text as the signature|.dsseEnvelope.signatures[0].sig = "see example.test"
CASES

base
SED="s/\$/$(printf '%21s' '')/" attach 11 "$INDEX" a.pub "$INDEX"
check "leaves a signed bundle with padding" 0 1

base
SED='s/,/, /g' attach 11 "$INDEX" a.pub "$INDEX"
check "copies a signed bundle with a space after commas" 0 0 "$(id 11)"

base
SED='s/^{/{"mediaType":"x",/' attach 11 "$INDEX" a.pub "$INDEX"
check "leaves a signed bundle with a repeated field" 0 1

base
attach 11 "$INDEX" a.pub "$INDEX"
jq -cj '.annotations["org.opencontainers.image.created"] = "2026-12-28T00:00:00Z"' \
  "$REGISTRY/up/manifests/$(id 11)" > "$REGISTRY/up/manifests/$(id 21)"
list up "$INDEX" "$(id 21)" "$BUNDLE"
check "copies the same bundle only once" 0 1 "$(id 11)"

base
for n in {21..35}; do attach "$n" "$INDEX" other.pub "$INDEX"; done
attach 11 "$INDEX" a.pub "$INDEX"
check "finds a signed attestation behind many others" 0 15 "$(id 11)"

base
for n in {21..31}; do attach "$n" "$INDEX" a.pub "$INDEX"; done
check "fails when there are more than 10 signed attestations" 1 1 "$(for n in {21..30}; do id "$n"; echo; done | paste -sd ' ')"

base
for n in {201..301}; do list up "$INDEX" "$(id "$n")" "$BUNDLE"; done
check "stops after 100 bundles" 1 101

base
attach 11 "$INDEX" a.pub "$INDEX"
list mirror "$INDEX" "$(id 11)" "$BUNDLE"
cp "$REGISTRY/up/manifests/$(id 11)" "$REGISTRY/mirror/manifests/"
check "skips the manifest when the mirror has it, ..." 0 0
CASES=$((CASES + 1))
if [ -f "$REGISTRY/mirror/blobs/$(jq -r '.layers[0].digest' "$REGISTRY/up/manifests/$(id 11)")" ]; then
  echo "ok   - ... but restores a lost bundle"
else
  echo "FAIL - ... but restores a lost bundle"
  FAILED=$((FAILED + 1))
fi

base
attach 11 "$INDEX" a.pub "$INDEX"
BROKEN="artifact list up@$AMD64"
check "copies the rest when one list can't be read" 1 1 "$(id 11)"

while IFS='|' read -r request warnings; do
  base
  attach 11 "$INDEX" a.pub "$INDEX"
  BROKEN="$request"
  check "fails when '${request%%@*}' fails" 1 "$warnings"
done << CASES
artifact list up|3
artifact list mirror|3
manifest get up@$INDEX|0
blob put|3
manifest put|1
CASES

echo
if [ "$FAILED" -gt 0 ]; then
  echo "$FAILED check(s) failed in $CASES cases"
  exit 1
fi
echo "All $CASES cases passed"
