#!/bin/sh
# Builds "build.noindex/kikitori Dev.app" with SwiftPM and code-signs it.
#
# The development app has an identifier of its own (app.kikitori.dev), so it shares no meetings,
# settings, or permissions with the released app, and it does not update itself.
# scripts/release.sh sets KIKITORI_RELEASE=1 and gets build.noindex/kikitori.app (app.kikitori):
# Developer ID only, with a trusted timestamp.
#
# TCC (microphone / system audio permission) remembers the app by its designated
# requirement. An ad-hoc signature changes on every build, so macOS would ask again
# each time. We sign with a stable certificate from the keychain instead:
#   KIKITORI_SIGN_IDENTITY=<SHA-1 or name>  explicit choice
#   otherwise the first "Apple Development" or "Developer ID Application" identity
#   otherwise ad-hoc ("-"), with a warning
#
# The version is the latest v* tag, or KIKITORI_VERSION. The build number, which is what
# Sparkle compares, is the number of commits (docs/release.md).
set -eu
cd "$(dirname "$0")/.."

# Everybody who works on the app builds it, so this is where a new clone gets its hooks. CI pushes nothing.
[ -n "${CI:-}" ] || ./scripts/check-leaks.py hooks --install

release="${KIKITORI_RELEASE:-}"
kinds='Apple Development|Developer ID Application'
timestamp=--timestamp=none
APP="build.noindex/kikitori Dev.app"
identifier=app.kikitori.dev
icon=AppIconDev
if [ -n "$release" ]; then
    kinds='Developer ID Application'
    timestamp=--timestamp
    APP=build.noindex/kikitori.app
    identifier=app.kikitori
    icon=AppIcon
fi
# The Hardened Runtime is on in every build, so a build at hand behaves like a release.
runtime=runtime

identity="${KIKITORI_SIGN_IDENTITY:-}"
if [ -z "$identity" ]; then
    identity="$(security find-identity -v -p codesigning \
        | grep -E "\"($kinds):" \
        | head -n 1 | awk '{print $2}')"
fi
if [ -z "$identity" ]; then
    if [ -n "$release" ]; then
        echo "error: a release needs a Developer ID Application certificate in the keychain." >&2
        exit 1
    fi
    echo "warning: no stable signing identity found; signing ad-hoc." >&2
    echo "warning: permissions will be requested again after every build." >&2
    identity="-"
    # Without a team, the Hardened Runtime would refuse to load Sparkle.framework.
    runtime=0
fi

version="${KIKITORI_VERSION:-$(git describe --tags --abbrev=0 --match 'v*' 2>/dev/null | sed 's/^v//')}"
build="$(git rev-list --count HEAD)"

./scripts/build-deps.sh
./scripts/fetch-voice-models.sh
swift build -c release
BIN="$(swift build -c release --show-bin-path)/Kikitori"

rm -rf "$APP"
# From before the development app had its own identifier: it would open the released app's meetings.
[ -n "$release" ] || rm -rf build.noindex/kikitori.app
mkdir -p "$APP/Contents/MacOS"
cp Resources/Info.plist "$APP/Contents/Info.plist"
plist() { /usr/libexec/PlistBuddy -c "$1" "$APP/Contents/Info.plist"; }
[ -z "$version" ] || plist "Set :CFBundleShortVersionString $version"
plist "Set :CFBundleVersion $build"
executable=kikitori
if [ -z "$release" ]; then
    executable=kikitori-dev
    plist "Set :CFBundleIdentifier $identifier"
    plist "Set :CFBundleName kikitori Dev"
    plist "Set :CFBundleDisplayName kikitori Dev"
    plist "Set :CFBundleExecutable $executable"
    # Without a feed, Sparkle cannot replace this app with the released one.
    plist "Delete :SUFeedURL"
    plist "Set :SUEnableAutomaticChecks false"
fi
cp "$BIN" "$APP/Contents/MacOS/$executable"
mkdir -p "$APP/Contents/Frameworks"
ditto "$(dirname "$BIN")/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
# Only sandboxed apps use these.
rm -rf "$APP/Contents/Frameworks/Sparkle.framework/XPCServices" \
    "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices"
mkdir -p "$APP/Contents/Resources/Licenses"
# Drawn by scripts/make-icon.swift.
cp "Resources/$icon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp .deps/src/COPYING "$APP/Contents/Resources/Licenses/webrtc-audio-processing-LICENSE.txt"
cp .deps/src/webrtc/LICENSE "$APP/Contents/Resources/Licenses/webrtc-LICENSE.txt"
cp .deps/src/webrtc/PATENTS "$APP/Contents/Resources/Licenses/webrtc-PATENTS.txt"
cp .deps/src/subprojects/abseil-cpp-*/LICENSE "$APP/Contents/Resources/Licenses/abseil-cpp-LICENSE.txt"
# The Meet marker table holds values from these two projects (experiments/meet-speaker/THIRD_PARTY_NOTICES.md).
upstream=experiments/meet-speaker/upstream/fixtures
cp "$upstream/vexa/LICENSE" "$APP/Contents/Resources/Licenses/vexa-LICENSE.txt"
cp "$upstream/vexa/NOTICE" "$APP/Contents/Resources/Licenses/vexa-NOTICE.txt"
cp "$upstream/anarlog/LICENSE" "$APP/Contents/Resources/Licenses/anarlog-LICENSE.txt"
# Tells voices apart (docs/voice-separation.md).
cp -R .deps/voice-models "$APP/Contents/Resources/VoiceModels"
fluid=.build/checkouts/FluidAudio
cp "$fluid/LICENSE" "$APP/Contents/Resources/Licenses/FluidAudio-LICENSE.txt"
cp "$fluid/ThirdPartyLicenses/fastcluster-LICENSE.md" "$APP/Contents/Resources/Licenses/fastcluster-LICENSE.md"
cp "$fluid/ThirdPartyLicenses/vbx-LICENSE.md" "$APP/Contents/Resources/Licenses/vbx-LICENSE.md"
cp Packages/HaasCoreML/LICENSE "$APP/Contents/Resources/Licenses/HaasCoreML-LICENSE.txt"
cp .build/checkouts/Sparkle/LICENSE "$APP/Contents/Resources/Licenses/Sparkle-LICENSE.txt"
cp THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/Licenses/THIRD_PARTY_NOTICES.md"
cp "$fluid/ThirdPartyLicenses/NemoTextProcessing-LICENSE.md" "$APP/Contents/Resources/Licenses/NemoTextProcessing-LICENSE.md"

sign() { codesign --force --sign "$identity" "$timestamp" --options "$runtime" "$@"; }
# Inside out: a signature covers what it contains.
sparkle="$APP/Contents/Frameworks/Sparkle.framework"
sign "$sparkle/Versions/B/Autoupdate"
sign "$sparkle/Versions/B/Updater.app"
sign "$sparkle"
sign --identifier "$identifier" --entitlements Resources/kikitori.entitlements "$APP"
codesign --verify --strict --deep "$APP"
echo "built $APP, version $(plist 'Print :CFBundleShortVersionString') ($build)"
