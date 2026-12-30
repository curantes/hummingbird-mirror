#!/usr/bin/env bash
# Tests for copy-signature.sh with stubs for regctl and cosign.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../copy-signature.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# The stub registry has the .sig manifest as <repository>/sig and blobs as
# <repository>/<digest>. Requests like $BROKEN fail.
mkdir "$WORK/bin" "$WORK/keys"
cat > "$WORK/bin/regctl" <<'STUB'
#!/usr/bin/env bash
if [ -n "$BROKEN" ] && [[ "$*" == "$BROKEN"* ]]; then echo "request failed [http 500]" >&2; exit 1; fi
case "$1 $2" in
  "manifest get") [ "$3" = "up:$TAG" ] && cat "$REGISTRY/up/sig" ;;
  "manifest put") [ "$3" = "mirror:$TAG" ] && cat > "$REGISTRY/mirror/sig" ;;
  "blob get") cat "$REGISTRY/$3/$4" ;;
  "blob put") cat > "$REGISTRY/$3/$5" ;;
  *) echo "unexpected: $*" >&2; exit 1 ;;
esac
STUB
# A signature "verifies" when it is the base64 of the key's name.
cat > "$WORK/bin/cosign" <<'STUB'
#!/usr/bin/env bash
while [ $# -gt 0 ]; do
  case "$1" in
    --key) key="$2" ;;
    --signature) signature="$2" ;;
  esac
  shift
done
[ "$(base64 -d < "$signature")" = "$(basename "$key")" ]
STUB
chmod +x "$WORK/bin/regctl" "$WORK/bin/cosign"
echo "key a" > "$WORK/keys/a.pub"
echo "key b" > "$WORK/keys/b.pub"
echo "key other" > "$WORK/other.pub"
DIGEST="sha256:$(printf 'a%.0s' {1..64})"
export PATH="$WORK/bin:$PATH" REGISTRY="$WORK/registry" BROKEN="" TAG="sha256-${DIGEST#sha256:}.sig"

reset() {
  rm -rf "$REGISTRY"
  mkdir -p "$REGISTRY/up" "$REGISTRY/mirror"
  BROKEN=""
  : > "$WORK/layers"
}
sign() { # sign <name> <key> [signed digest]
  local digest key="$WORK/keys/$2"
  [ -f "$key" ] || key="$WORK/other.pub"
  jq -ncj --arg name "$1" --arg d "${3:-$DIGEST}" \
    '{critical: {identity: {"docker-reference": $name}, image: {"docker-manifest-digest": $d}}}' > "$WORK/payload"
  digest="sha256:$(sha256sum < "$WORK/payload" | cut -d ' ' -f 1)"
  jq -nc --arg d "$digest" --argjson size "$(wc -c < "$WORK/payload")" --arg sig "$(printf '%s' "$2" | base64)" \
    --rawfile key "$key" '
    ({apiVersion: "0.0.1", kind: "hashedrekord", spec: {
        data: {hash: {algorithm: "sha256", value: ($d | ltrimstr("sha256:"))}},
        signature: {content: $sig, publicKey: {content: ($key | @base64)}}}} | tojson | @base64) as $body
    | {SignedEntryTimestamp: "c2V0", Payload: {body: $body, integratedTime: 1, logIndex: 2, logID: ("a" * 64)}} as $log
    | {mediaType: "application/vnd.dev.cosign.simplesigning.v1+json", size: $size, digest: $d, annotations: {
        "dev.cosignproject.cosign/signature": $sig, "dev.sigstore.cosign/bundle": ($log | tojson)}}' >> "$WORK/layers"
  mv "$WORK/payload" "$REGISTRY/up/$digest"
}
# Writes the upstream manifest as cosign does, changed by a jq filter
publish() { # publish [jq filter]
  local config="$WORK/config"
  jq -scj '{architecture: "", created: "0001-01-01T00:00:00Z", history: map({created: "0001-01-01T00:00:00Z"}),
    os: "", rootfs: {type: "layers", diff_ids: map(.digest)}, config: {}}' "$WORK/layers" > "$config"
  jq -scj --arg d "sha256:$(sha256sum < "$config" | cut -d ' ' -f 1)" --argjson size "$(wc -c < "$config")" \
    '{schemaVersion: 2, mediaType: "application/vnd.oci.image.manifest.v1+json",
      config: {mediaType: "application/vnd.oci.image.config.v1+json", size: $size, digest: $d}, layers: .}' "$WORK/layers" \
    > "$WORK/clean"
  jq -cj "${1:-.}" "$WORK/clean" > "$REGISTRY/up/sig"
}

FAILED=0
CASES=0
# check <description> <expected exit code> <expected warnings> <condition on the mirror's manifest>
#   The condition is a jq filter, "clean" for the manifest cosign wrote, or
#   "none" for no manifest.
check() {
  local desc="$1" want="$2" warnings="$3" condition="$4" got mirror="$REGISTRY/mirror/sig" ok=0
  CASES=$((CASES + 1))
  "$SCRIPT" "up@$DIGEST" mirror "$WORK/keys" > "$WORK/out" 2> "$WORK/err"
  got=$?
  case "$condition" in
    none) [ ! -e "$mirror" ] || ok=1 ;;
    clean) cmp -s "$WORK/clean" "$mirror" || ok=1 ;;
    *) jq -e "$condition" "$mirror" > /dev/null 2>&1 || ok=1 ;;
  esac
  if [ "$got" -eq "$want" ] && [ "$ok" -eq 0 ] && [ "$(grep -c '^::warning::' "$WORK/out")" -eq "$warnings" ]; then
    echo "ok   - $desc"
  else
    echo "FAIL - $desc: exit code $got, expected $want; mirror not as expected ($condition), or not $warnings warning(s)"
    sed 's/^/       /' "$WORK/out" "$WORK/err"
    FAILED=$((FAILED + 1))
  fi
}

reset; sign img:1 a.pub; sign img:1.2 b.pub; publish
check "copies valid signatures unchanged" 0 0 clean

reset; sign img:1 a.pub; publish; sign img:junk other.pub
jq -cj --slurpfile l "$WORK/layers" '.layers = $l' "$WORK/clean" > "$REGISTRY/up/sig"
check "leaves a signature with another key" 0 1 clean

reset; sign img:1 a.pub; publish; sign img:1 a.pub "sha256:$(printf 'b%.0s' {1..64})"
jq -cj --slurpfile l "$WORK/layers" '.layers = $l' "$WORK/clean" > "$REGISTRY/up/sig"
check "leaves a signature of another image" 0 1 clean

while IFS='|' read -r desc filter; do
  reset; sign img:1 a.pub; publish "$filter"
  check "drops $desc" 0 1 clean
done << 'CASES'
a subject|.subject = {digest: "sha256:x"}
annotations of the manifest|.annotations = {note: "x"}
another config|.config.digest = "sha256:x"
another annotation of a layer|.layers[0].annotations.note = "x"
a URL in a layer|.layers[0].urls = ["https://example.test"]
a layer of another type|.layers += [{mediaType: "text/plain", size: 1, digest: "sha256:x"}]
CASES

reset; sign img:1 a.pub
publish '.layers[0].annotations["dev.sigstore.cosign/bundle"] = "see example.test"'
check "drops a log entry in another form" 0 1 '.layers[0].annotations | keys == ["dev.cosignproject.cosign/signature"]'

reset; sign img:1 a.pub
publish '.layers[0].annotations["dev.sigstore.cosign/bundle"] |= (fromjson | .Payload.body = ("see example.test" | @base64) | tojson)'
check "drops a log entry with other content" 0 1 '.layers[0].annotations | keys == ["dev.cosignproject.cosign/signature"]'

reset; sign img:1 other.pub; publish
check "fails without a valid signature" 1 0 none

reset; sign img:1 a.pub; publish '.layers = []'
check "fails without any signature" 1 0 none

for request in "manifest get" "blob get" "blob put" "manifest put"; do
  reset; sign img:1 a.pub; publish
  BROKEN="$request"
  check "fails when '$request' fails" 1 0 none
done

echo
if [ "$FAILED" -gt 0 ]; then
  echo "$FAILED check(s) failed in $CASES cases"
  exit 1
fi
echo "All $CASES cases passed"
