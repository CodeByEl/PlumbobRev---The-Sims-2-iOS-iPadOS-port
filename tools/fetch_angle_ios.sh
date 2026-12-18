#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
DEST="ios/third_party/angle/prebuilt"
mkdir -p "$DEST"
if [ -d "$DEST/angle-ios/libEGL.xcframework" ]; then
    echo "ANGLE for iOS already present in $DEST/angle-ios"
    exit 0
fi
gh release download --repo jm2/angle-ios --pattern "angle-ios-*.tar.gz" --dir "$DEST"
tar -xzf "$DEST"/angle-ios-*.tar.gz -C "$DEST"
rm -f "$DEST"/angle-ios-*.tar.gz
echo "ANGLE for iOS ready in $DEST/angle-ios"
