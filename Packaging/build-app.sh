#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
SCRATCH_PATH="${ALSOUND_SCRATCH_PATH:-/private/tmp/alsound-swift-build-v2}"
export CLANG_MODULE_CACHE_PATH="${ALSOUND_CLANG_CACHE:-/private/tmp/alsound-clang-cache}"
mkdir -p "$SCRATCH_PATH" "$CLANG_MODULE_CACHE_PATH"

SWIFT_ARGS=(--disable-sandbox --scratch-path "$SCRATCH_PATH" -c "$CONFIG" --arch arm64)
swift build "${SWIFT_ARGS[@]}" --product AlSound
BIN_DIR="$(swift build "${SWIFT_ARGS[@]}" --show-bin-path)"

APP="build/AlSound.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/AlSound" "$APP/Contents/MacOS/AlSound"
cp Packaging/Info.plist "$APP/Contents/Info.plist"
cp Packaging/AlSound.icns "$APP/Contents/Resources/AlSound.icns"
cp LICENSE NOTICE.md "$APP/Contents/Resources/"

for bundle in "$BIN_DIR"/*.bundle; do
    [ -e "$bundle" ] || continue
    cp -R "$bundle" "$APP/Contents/Resources/"
done
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Una firma ad-hoc puede requerir renovar el permiso de captura después
# de cada compilación.
xattr -cr "$APP"
IDENTITY="${CODESIGN_IDENTITY:--}"
codesign --force --deep --options runtime --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "App creada: $APP"
