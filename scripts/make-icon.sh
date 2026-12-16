#!/bin/bash
# Regenerates Resources/AppIcon.icns from scripts/make-icon.swift.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

swiftc -o "$WORK/make-icon" "$ROOT/scripts/make-icon.swift"

ICONSET="$WORK/AppIcon.iconset"
mkdir "$ICONSET"
for size in 16 32 128 256 512; do
  "$WORK/make-icon" "$ICONSET/icon_${size}x${size}.png" $size
  double=$((size * 2))
  "$WORK/make-icon" "$ICONSET/icon_${size}x${size}@2x.png" $double
done

mkdir -p "$ROOT/Resources"
iconutil -c icns "$ICONSET" -o "$ROOT/Resources/AppIcon.icns"
echo "Wrote $ROOT/Resources/AppIcon.icns"
