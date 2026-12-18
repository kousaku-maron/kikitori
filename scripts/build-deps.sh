#!/bin/sh
# Builds WebRTC AEC3 (freedesktop webrtc-audio-processing, BSD-3-Clause) and its abseil
# (Apache-2.0) as static libraries into .deps/, so the app does not need Homebrew at runtime.
# Needs: brew install meson ninja
set -eu
cd "$(dirname "$0")/.."
DEPS="$PWD/.deps"
export MACOSX_DEPLOYMENT_TARGET=14.2  # match Package.swift
REV=d0569cf  # webrtc-audio-processing 2.1+, 2025-11-10 (same as experiments/echo)
[ -f "$DEPS/lib/libwebrtc-audio-processing-2.a" ] && [ -f "$DEPS/REV" ] && [ "$(cat "$DEPS/REV")" = "$REV" ] && exit 0

mkdir -p "$DEPS"
[ -d "$DEPS/src" ] || git clone -q https://gitlab.freedesktop.org/pulseaudio/webrtc-audio-processing.git "$DEPS/src"
git -C "$DEPS/src" checkout -q "$REV"
rm -rf "$DEPS/build"
meson setup "$DEPS/build" "$DEPS/src" --buildtype=release -Ddefault_library=static \
    --force-fallback-for=abseil-cpp --prefix="$DEPS" >/dev/null
ninja -C "$DEPS/build" webrtc/modules/audio_processing/libwebrtc-audio-processing-2.a >/dev/null

# One archive with WebRTC and every abseil object it may need.
mkdir -p "$DEPS/lib"
find "$DEPS/build" -name '*.a' > "$DEPS/archives.txt"
libtool -static -o "$DEPS/lib/libwebrtc-audio-processing-2.a" $(cat "$DEPS/archives.txt") 2>/dev/null
echo "$REV" > "$DEPS/REV"
echo "built $DEPS/lib/libwebrtc-audio-processing-2.a"
