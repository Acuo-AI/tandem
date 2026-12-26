#!/usr/bin/env bash
set -euo pipefail

APP_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$APP_ROOT"
source "$APP_ROOT/../../scripts/settings-environment.sh"

NAME="Tandem"
DISPLAY_NAME="Tandem"
BUNDLE_NAME="Tandem"
BUNDLE_ID="app.tandem.mac"
LOGO="Sources/$NAME/Resources/tandem-icon.png"
BUILD_DIR="build"

python_supported() { "$1" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 14) else 1)' 2>/dev/null; }
PYTHON="$(tandem_setting TANDEM_PACKAGE_PYTHON)"
if [ -z "$PYTHON" ]; then
  for candidate in python3.14 python3.15 python3; do
    if command -v "$candidate" >/dev/null 2>&1 && python_supported "$candidate"; then PYTHON="$candidate"; break; fi
  done
fi
if [ -z "$PYTHON" ] || ! python_supported "$PYTHON"; then
  echo "Packaging needs Python 3.14 or later. Install it, or set TANDEM_PACKAGE_PYTHON to its path." >&2
  exit 1
fi
APP="$BUILD_DIR/$BUNDLE_NAME.app"
if [ ! -s "$APP_ROOT/../../VERSION" ]; then
  echo "package.sh: the repository's root VERSION file is missing or empty" >&2
  exit 1
fi
VERSION="$(tr -d '[:space:]' < "$APP_ROOT/../../VERSION")"
BUILD_NUM="$(git rev-parse --short HEAD 2>/dev/null || echo 0)"

echo "==> Tandem $VERSION ($BUILD_NUM)"

echo "==> Icon"
ICONSET="$BUILD_DIR/Tandem.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size"       "$LOGO" --out "$ICONSET/icon_${size}x${size}.png"      >/dev/null
  sips -z $((size*2)) $((size*2)) "$LOGO" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$BUILD_DIR/Tandem.icns"

RUNTIME_STAGE="$(mktemp -d "$BUILD_DIR/.runtime.XXXXXX")"
SEAL="Sources/$NAME/TandemPackagedRuntimeSeal.swift"
if [ -e "$SEAL" ]; then echo "A runtime package build is already staged" >&2; rmdir "$RUNTIME_STAGE"; exit 1; fi
trap 'rm -rf "$RUNTIME_STAGE"; rm -f "$SEAL"' EXIT
CACHE="$(tandem_setting TANDEM_RUNTIME_CACHE)"
RUNTIME_ARGS=(--destination "$RUNTIME_STAGE/TandemRuntime" --cache "${CACHE:-$APP_ROOT/build/runtime-cache}" --seal-source "$SEAL")
if [ "$(tandem_setting TANDEM_RUNTIME_OFFLINE)" = "1" ]; then RUNTIME_ARGS+=(--offline); fi
"$PYTHON" "$APP_ROOT/scripts/package_runtime.py" "${RUNTIME_ARGS[@]}"
RUNTIME_SHA="$(shasum -a 256 "$RUNTIME_STAGE/TandemRuntime/manifest.json" | cut -d ' ' -f 1)"

# 2. Release build
echo "==> swift build -c release"
swift build -c release --product "$NAME" -Xswiftc -DTANDEM_PACKAGED_RUNTIME
swift build -c release --product TandemShare -Xswiftc -DTANDEM_PACKAGED_RUNTIME

BIN="$(swift build -c release --show-bin-path)"

# 3. Assemble bundle
echo "==> Assemble $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/$NAME" "$APP/Contents/MacOS/$NAME"
cp "$BUILD_DIR/Tandem.icns" "$APP/Contents/Resources/Tandem.icns"
for b in "$BIN"/*.bundle; do [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"; done

cp -R "$RUNTIME_STAGE/TandemRuntime" "$APP/Contents/Resources/TandemRuntime"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$DISPLAY_NAME</string>
  <key>CFBundleDisplayName</key><string>$DISPLAY_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundleIconFile</key><string>Tandem</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>$BUNDLE_ID.oauth</string>
    <key>CFBundleURLSchemes</key><array><string>tandem-oauth</string></array>
  </dict></array>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUM</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>Tandem uses your location when you ask for local weather.</string>
  <key>NSLocationUsageDescription</key><string>Tandem uses your location when you ask for local weather.</string>
  <key>NSMicrophoneUsageDescription</key><string>Tandem uses the microphone to dictate your message on this Mac.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Tandem looks for model servers you can connect to on your network.</string>
  <key>NSBonjourServices</key>
  <array>
    <string>_estia._tcp</string>
    <string>_openai._tcp</string>
    <string>_ollama._tcp</string>
    <string>_llamacpp._tcp</string>
    <string>_lmstudio._tcp</string>
    <string>_llm-api._tcp</string>
    <string>_comfyui._tcp</string>
    <string>_tandem-chat._tcp</string>
  </array>
  <key>NSRemindersFullAccessUsageDescription</key><string>Tandem reads and writes your Reminders lists.</string>
</dict>
</plist>
PLIST

mkdir -p "$APP/Contents/Helpers"
cp "$BIN/TandemShare" "$APP/Contents/Helpers/TandemShare"
xcrun swiftc -swift-version 6 -target "$(uname -m)-apple-macosx26.0" \
  Sources/Tandem/SafeAppReplacement.swift scripts/app-replacement/main.swift \
  -o "$APP/Contents/Helpers/TandemAppReplacement"

"$PYTHON" "$APP_ROOT/scripts/sign.py" "$APP"
"$PYTHON" "$APP_ROOT/scripts/package_runtime.py" --verify --destination "$APP/Contents/Resources/TandemRuntime" --manifest-sha256 "$RUNTIME_SHA"

rm -rf "$ICONSET"
echo "==> Done: $APP_ROOT/$APP  (v$VERSION, build $BUILD_NUM)"
