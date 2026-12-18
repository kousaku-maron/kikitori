#!/bin/sh
# Downloads the Core ML models that tell voices apart (21 MB, CC-BY-4.0, docs/voice-separation.md)
# into .deps/voice-models, at a fixed revision and checked against scripts/voice-models.sha256.
# The app never downloads them itself.
set -eu
cd "$(dirname "$0")/.."
REV=7eab74f3463c736418d0eb10296261ae581146c9
BASE="https://huggingface.co/FluidInference/speaker-diarization-coreml/resolve/$REV"
SUMS="$PWD/scripts/voice-models.sha256"
OUT="$PWD/.deps/voice-models"
[ -d "$OUT" ] && (cd "$OUT" && shasum -a 256 --check --status "$SUMS" 2>/dev/null) && exit 0

rm -rf "$OUT.tmp"
mkdir -p "$OUT.tmp"
while read -r _ file; do
    mkdir -p "$OUT.tmp/$(dirname "$file")"
    printf 'url = "%s/%s"\noutput = "%s/%s"\n' "$BASE" "$file" "$OUT.tmp" "$file"
done < "$SUMS" > "$OUT.urls"
curl --fail --silent --show-error --location --retry 5 --retry-all-errors --parallel --config "$OUT.urls"
(cd "$OUT.tmp" && shasum -a 256 --check --quiet "$SUMS")
rm -rf "$OUT" "$OUT.urls"
mv "$OUT.tmp" "$OUT"
echo "fetched $OUT"
