#!/bin/sh
# Builds build/kikitori.app with SwiftPM and code-signs it.
#
# TCC (microphone / system audio permission) remembers the app by its designated
# requirement. An ad-hoc signature changes on every build, so macOS would ask again
# each time. We sign with a stable certificate from the keychain instead:
#   KIKITORI_SIGN_IDENTITY=<SHA-1 or name>  explicit choice
#   otherwise the first "Apple Development" or "Developer ID Application" identity
#   otherwise ad-hoc ("-"), with a warning
set -eu
cd "$(dirname "$0")/.."

identity="${KIKITORI_SIGN_IDENTITY:-}"
if [ -z "$identity" ]; then
    identity="$(security find-identity -v -p codesigning \
        | grep -E '"(Apple Development|Developer ID Application):' \
        | head -n 1 | awk '{print $2}')"
fi
if [ -z "$identity" ]; then
    echo "warning: no stable signing identity found; signing ad-hoc." >&2
    echo "warning: permissions will be requested again after every build." >&2
    identity="-"
fi

./scripts/build-deps.sh
./scripts/fetch-voice-models.sh
swift build -c release
BIN="$(swift build -c release --show-bin-path)/Kikitori"

APP=build/kikitori.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$BIN" "$APP/Contents/MacOS/kikitori"
mkdir -p "$APP/Contents/Resources/Licenses"
# Drawn by scripts/make-icon.swift.
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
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
cp THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/Licenses/THIRD_PARTY_NOTICES.md"
cp "$fluid/ThirdPartyLicenses/NemoTextProcessing-LICENSE.md" "$APP/Contents/Resources/Licenses/NemoTextProcessing-LICENSE.md"

codesign --force --sign "$identity" --timestamp=none --identifier app.kikitori "$APP"
codesign --verify --strict "$APP"
codesign --display --requirements - "$APP" 2>&1 | grep designated
echo "built $APP"
