#!/bin/bash
set -euo pipefail

IDENTITY="Developer ID Application: Johannes Warn (X4Q384825H)"
SCHEME="Gosta"
CONFIG="Release"
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED_DATA="$PROJECT_DIR/build"
APP="$DERIVED_DATA/Build/Products/$CONFIG/$SCHEME.app"
OUTPUT="$PROJECT_DIR/$SCHEME.zip"

echo "==> Building $CONFIG..."
xcodebuild -project "$PROJECT_DIR/$SCHEME.xcodeproj" \
    -scheme "$SCHEME" \
    -configuration "$CONFIG" \
    -derivedDataPath "$DERIVED_DATA" \
    build \
    2>&1 | tail -5

if [ ! -d "$APP" ]; then
    echo "ERROR: Build output not found at $APP"
    exit 1
fi

echo ""
echo "==> Signing bundled binaries with hardened runtime..."
find "$APP" -type f \( -name "rg" -o -name "*.node" -o -name "node" \) | while read -r f; do
    echo "  $(basename "$f")"
    codesign --force --options runtime --sign "$IDENTITY" "$f"
done

echo ""
echo "==> Signing app bundle..."
codesign --deep --force --options runtime --sign "$IDENTITY" "$APP"
codesign -v --verbose "$APP"

echo ""
echo "==> Verifying Gatekeeper..."
spctl --assess --type execute --verbose "$APP" 2>&1 || true

echo ""
echo "==> Creating zip..."
rm -f "$OUTPUT"
cd "$(dirname "$APP")"
ditto -c -k --sequesterRsrc --keepParent "$(basename "$APP")" "$OUTPUT"

SIZE=$(du -h "$OUTPUT" | cut -f1)
echo ""
echo "==> Done: $OUTPUT ($SIZE)"
