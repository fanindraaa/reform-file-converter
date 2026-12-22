#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Reform"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"

# Ensure full Xcode toolchain (required for SwiftUI macros like @State/@Bindable)
if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  CURRENT_DEV="$(xcode-select -p 2>/dev/null || true)"
  if [[ "$CURRENT_DEV" == "/Library/Developer/CommandLineTools" || -z "$CURRENT_DEV" ]]; then
    for xcode in /Applications/Xcode*.app/Contents/Developer; do
      if [[ -d "$xcode" ]]; then
        export DEVELOPER_DIR="$xcode"
        break
      fi
    done
  fi
fi

echo "Building $APP_NAME (release)…"
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/Reform"
if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: Binary not found at $BIN_PATH" >&2
  exit 1
fi

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# Copy bundled resources and SwiftPM resource bundle if present
cp "$ROOT_DIR/Sources/ReformCore/Resources/lottie.min.js" "$APP_BUNDLE/Contents/Resources/lottie.min.js"
cp "$ROOT_DIR/Sources/ReformCore/Resources/reform_icon.png" "$APP_BUNDLE/Contents/Resources/reform_icon.png"
BUNDLE_SRC="$(dirname "$BIN_PATH")/Reform_ReformCore.bundle"
if [[ -d "$BUNDLE_SRC" ]]; then
  cp -R "$BUNDLE_SRC" "$APP_BUNDLE/Contents/Resources/"
fi

echo "Copying Reform AppIcon.icns…"
cp "$ROOT_DIR/Sources/ReformCore/Resources/Reform.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

cat > "$APP_BUNDLE/Contents/PkgInfo" <<'EOF'
APPL????
EOF

cat > "$APP_BUNDLE/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>Reform</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.reform.menubar</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Reform</string>
  <key>CFBundleDisplayName</key>
  <string>Reform</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key>
      <string>Any File or Folder</string>
      <key>CFBundleTypeRole</key>
      <string>Viewer</string>
      <key>LSHandlerRank</key>
      <string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.item</string>
        <string>public.folder</string>
      </array>
    </dict>
  </array>
</dict>
</plist>
EOF

# Ad-hoc signing (no Apple Developer account required). Fail loudly if signing fails,
# and enable the Hardened Runtime for basic process hardening.
echo "Signing $APP_NAME (ad-hoc, hardened runtime)…"
codesign --force --sign - --options runtime "$APP_BUNDLE"
codesign --verify --strict "$APP_BUNDLE"

echo "Built $APP_BUNDLE successfully!"
