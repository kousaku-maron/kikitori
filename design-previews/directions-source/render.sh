#!/bin/sh
# Draws design-previews/direction-*/*.png again.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
swiftc -swift-version 5 -o "$out/render" "$here"/*.swift
"$out/render" "$here/.."
