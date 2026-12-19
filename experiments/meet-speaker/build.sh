#!/bin/sh
# Builds build.noindex/MeetSpeaker.app. The Accessibility permission is granted to this app, so it is
# signed with the same stable identity choice as scripts/build-app.sh (KIKITORI_SIGN_IDENTITY,
# else the first Apple Development / Developer ID identity, else ad-hoc).
set -eu
cd "$(dirname "$0")"

identity="${KIKITORI_SIGN_IDENTITY:-}"
if [ -z "$identity" ]; then
    identity="$(security find-identity -v -p codesigning \
        | grep -E '"(Apple Development|Developer ID Application):' \
        | head -n 1 | awk '{print $2}')"
fi
if [ -z "$identity" ]; then
    echo "warning: no stable signing identity; signing ad-hoc, so the permission resets on every build." >&2
    identity="-"
fi

swift build -c release
BIN="$(swift build -c release --show-bin-path)/MeetSpeaker"

APP=build.noindex/MeetSpeaker.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>app.kikitori.meet-speaker</string>
  <key>CFBundleName</key><string>MeetSpeaker</string>
  <key>CFBundleExecutable</key><string>MeetSpeaker</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>14.2</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
cp "$BIN" "$APP/Contents/MacOS/MeetSpeaker"
codesign --force --sign "$identity" --timestamp=none --identifier app.kikitori.meet-speaker "$APP"
codesign --verify --strict "$APP"
echo "built $APP"
