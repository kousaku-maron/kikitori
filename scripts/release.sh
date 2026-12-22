#!/bin/sh
# Makes the files of one release in build.noindex/release/: kikitori.zip (signed, notarized, stapled)
# and appcast.xml. It publishes nothing; .github/workflows/release.yml does (docs/release.md).
#
#   scripts/release.sh <version>     for example 0.2.0
#
# Notarizes with the notarytool keychain profile "kikitori", from the keychain file
# $NOTARY_KEYCHAIN if set. Signs the update with
# $SPARKLE_ED_PRIVATE_KEY, or with the key in the login keychain.
#   KIKITORI_SKIP_NOTARIZATION=1     tries the rest without Apple
#
# The log is public in CI, so it must not name the certificate or the team.
set -eu
cd "$(dirname "$0")/.."

version="${1:?usage: scripts/release.sh <version>}"
if ! printf '%s\n' "$version" | grep -qxE '[0-9]+\.[0-9]+\.[0-9]+'; then
    echo "error: the version must look like 1.2.3, not $version" >&2
    exit 1
fi

# What the build runs does not get to see the key.
sparkle_key="${SPARKLE_ED_PRIVATE_KEY:-}"
unset SPARKLE_ED_PRIVATE_KEY

KIKITORI_VERSION="$version" KIKITORI_RELEASE=1 ./scripts/build-app.sh

APP=build.noindex/kikitori.app
out=build.noindex/release
rm -rf "$out"
mkdir -p "$out"

if [ -z "${KIKITORI_SKIP_NOTARIZATION:-}" ]; then
    upload=build.noindex/notarize.zip
    ditto -c -k --keepParent "$APP" "$upload"
    reply="$(xcrun notarytool submit "$upload" --keychain-profile kikitori \
        ${NOTARY_KEYCHAIN:+--keychain "$NOTARY_KEYCHAIN"} --wait --timeout 30m --output-format json)" || true
    rm -f "$upload"
    field() { printf '%s' "$reply" | plutil -extract "$1" raw -o - - 2>/dev/null || true; }
    if [ "$(field status)" != Accepted ]; then
        echo "error: notarization ended with status '$(field status)'." >&2
        echo "See why on a Mac with the profile: xcrun notarytool log $(field id) --keychain-profile kikitori" >&2
        exit 1
    fi
    echo "notarized"
    xcrun stapler staple -q "$APP"
    # What Gatekeeper says on another Mac. Its output names the certificate.
    if ! spctl --assess --type execute "$APP" >/dev/null 2>&1; then
        echo "error: Gatekeeper refuses the notarized app." >&2
        exit 1
    fi
else
    echo "warning: not notarized; do not publish this." >&2
fi

ditto -c -k --keepParent "$APP" "$out/kikitori.zip"

tag_url="https://github.com/kousaku-maron/kikitori/releases"
appcast() {
    .build/artifacts/sparkle/Sparkle/bin/generate_appcast "$@" \
        --download-url-prefix "$tag_url/download/v$version/" \
        --link "$tag_url/tag/v$version" "$out"
}
if [ -n "$sparkle_key" ]; then
    printf '%s' "$sparkle_key" | appcast --ed-key-file -
else
    appcast --account app.kikitori
fi

# With a key that does not match SUPublicEDKey, generate_appcast only warns and leaves signatures out.
# Without the last two, a Mac that cannot run the app would be offered the update.
macos="$(plutil -extract LSMinimumSystemVersion raw Resources/Info.plist)"
for part in 'sparkle:edSignature=' 'sparkle-signatures' "<sparkle:shortVersionString>$version<" \
    "<sparkle:minimumSystemVersion>$macos<" '<sparkle:hardwareRequirements>arm64<'; do
    if ! grep -q "$part" "$out/appcast.xml"; then
        echo "error: the appcast has no $part" >&2
        exit 1
    fi
done
echo "made $out/kikitori.zip and $out/appcast.xml"
