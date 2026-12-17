#!/bin/sh
# Builds webrtc/aec3-offline against freedesktop's webrtc-audio-processing (BSD-3-Clause).
# Needs: brew install meson ninja abseil pkg-config
set -eu
cd "$(dirname "$0")"
WORK=.work
REV=d0569cf  # webrtc-audio-processing 2.1+, 2025-11-10
[ -d "$WORK/src" ] || git clone -q https://gitlab.freedesktop.org/pulseaudio/webrtc-audio-processing.git "$WORK/src"
git -C "$WORK/src" checkout -q "$REV"
[ -d "$WORK/build" ] || meson setup "$WORK/build" "$WORK/src" --buildtype=release -Ddefault_library=static
ninja -C "$WORK/build" webrtc/modules/audio_processing/libwebrtc-audio-processing-2.a
ABSL="$(pkg-config --libs absl_strings absl_synchronization absl_base absl_optional absl_flat_hash_map 2>/dev/null || echo "-L$(brew --prefix abseil)/lib")"
c++ -std=c++17 -O2 aec3-offline.cpp -o aec3-offline \
    -I"$WORK/src" -I"$WORK/src/webrtc" -I"$(brew --prefix abseil)/include" \
    "$WORK/build/webrtc/modules/audio_processing/libwebrtc-audio-processing-2.a" \
    $ABSL -framework CoreFoundation
echo "built $(pwd)/aec3-offline"
