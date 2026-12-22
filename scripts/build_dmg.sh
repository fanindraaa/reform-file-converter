#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="Reform"
APP_BUNDLE="$ROOT_DIR/build/$APP_NAME.app"
DIST_DIR="$ROOT_DIR/dist"
VOL_ICON="$ROOT_DIR/Sources/ReformCore/Resources/Reform.icns"

if [[ ! -d "$APP_BUNDLE" ]]; then
  echo "Error: $APP_BUNDLE not found. Run ./scripts/build_app.sh first." >&2
  exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist" 2>/dev/null || echo "1.0.0")"
ARCH="$(uname -m)"
DMG_NAME="$APP_NAME-$VERSION-macOS-$ARCH.dmg"
DMG_OUT="$DIST_DIR/$DMG_NAME"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/reform_dmg.XXXXXX")"
STAGE_DIR="$TMP_DIR/staging"
RW_DMG="$TMP_DIR/$APP_NAME-rw.asif"
BG_PNG="$TMP_DIR/dmg-background.png"
MOUNT_DIR=""

cleanup() {
  if [[ -n "$MOUNT_DIR" && -d "$MOUNT_DIR" ]]; then
    diskutil eject "$MOUNT_DIR" >/dev/null 2>&1 || hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

mkdir -p "$DIST_DIR" "$STAGE_DIR/.background"

echo "Generating Retina DMG background…"
cat > "$TMP_DIR/make_bg.swift" <<'SWIFT'
import AppKit

let outPath = CommandLine.arguments[1]
let width: CGFloat = 620
let height: CGFloat = 400
let scale: CGFloat = 2
let pxW = Int(width * scale)
let pxH = Int(height * scale)

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: pxW,
    pixelsHigh: pxH,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fputs("Failed creating bitmap\n", stderr)
    exit(1)
}
rep.size = NSSize(width: width, height: height)

NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = ctx
let cg = ctx.cgContext

// Subtle crisp white -> very soft cool blue background matching Reform's UI
let colors = [
    NSColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 1.0).cgColor,
    NSColor(red: 0.96, green: 0.98, blue: 1.00, alpha: 1.0).cgColor
] as CFArray
let space = CGColorSpaceCreateDeviceRGB()
let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0.0, 1.0])!
cg.drawLinearGradient(gradient, start: CGPoint(x: width / 2, y: height), end: CGPoint(x: width / 2, y: 0), options: [])

// Subtle top heading
let titleAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 18, weight: .semibold),
    .foregroundColor: NSColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 1.0)
]
let title = "Install Reform" as NSString
let titleSize = title.size(withAttributes: titleAttrs)
title.draw(at: NSPoint(x: (width - titleSize.width) / 2, y: height - 62), withAttributes: titleAttrs)

let subAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 12, weight: .regular),
    .foregroundColor: NSColor(red: 0.44, green: 0.48, blue: 0.54, alpha: 1.0)
]
let sub = "Drag Reform into Applications to get started" as NSString
let subSize = sub.size(withAttributes: subAttrs)
sub.draw(at: NSPoint(x: (width - subSize.width) / 2, y: height - 83), withAttributes: subAttrs)

// Modern blue arrow connecting Reform.app -> Applications (AppKit y=0 is bottom)
let arrowY = height - 192
let startX: CGFloat = 258
let endX: CGFloat = 362
let arrowColor = NSColor(red: 0.00, green: 0.48, blue: 1.00, alpha: 0.85)
arrowColor.setStroke()

let shaft = NSBezierPath()
shaft.lineWidth = 3.0
shaft.lineCapStyle = .round
shaft.move(to: NSPoint(x: startX, y: arrowY))
shaft.line(to: NSPoint(x: endX - 2, y: arrowY))
shaft.stroke()

let head = NSBezierPath()
head.lineWidth = 3.0
head.lineCapStyle = .round
head.lineJoinStyle = .round
head.move(to: NSPoint(x: endX - 12, y: arrowY + 10))
head.line(to: NSPoint(x: endX, y: arrowY))
head.line(to: NSPoint(x: endX - 12, y: arrowY - 10))
head.stroke()

// Soft dashed horizontal guide line at bottom above INSTALL.txt
let footAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
    .foregroundColor: NSColor(red: 0.50, green: 0.54, blue: 0.60, alpha: 1.0)
]
let foot = "See INSTALL.txt below for first-launch steps & optional ffmpeg install" as NSString
let footSize = foot.size(withAttributes: footAttrs)
foot.draw(at: NSPoint(x: (width - footSize.width) / 2, y: 18), withAttributes: footAttrs)

NSGraphicsContext.restoreGraphicsState()

let pngData = rep.representation(using: .png, properties: [:])!
try pngData.write(to: URL(fileURLWithPath: outPath))
SWIFT

swift "$TMP_DIR/make_bg.swift" "$BG_PNG"

echo "Staging files…"
ditto "$APP_BUNDLE" "$STAGE_DIR/$APP_NAME.app"
ln -s /Applications "$STAGE_DIR/Applications"
cp "$BG_PNG" "$STAGE_DIR/.background/dmg-background.png"

cat > "$STAGE_DIR/INSTALL.txt" <<'EOF'
1. Drag Reform.app into Applications.

2. First launch (Reform is distributed without a paid Apple Developer
   account, so macOS will ask for your approval once). Do either of these:
   a) Remove the quarantine flag in Terminal (run once):
        xattr -dr com.apple.quarantine /Applications/Reform.app
      Then open Reform from Applications.
   b) Or in Finder: right-click (Control-click) Reform.app, choose Open,
      then confirm Open. If macOS says the app cannot be opened, go to
      System Settings > Privacy & Security, scroll down and click
      "Open Anyway".

3. Install ffmpeg: required for video and audio conversion, and strongly
   recommended so every format works:
     brew install ffmpeg webp
   (This installs ffmpeg, ffprobe and the WebP tools. If you don't have
   Homebrew, install it first from https://brew.sh)
   After installing, restart Reform. It automatically finds ffmpeg in
   /opt/homebrew/bin and /usr/local/bin.

4. Open Reform from Applications (it appears in the menu bar).
EOF

echo "Creating writable DMG…"
if diskutil image create --help >/dev/null 2>&1; then
  diskutil image create blank \
    --format ASIF \
    --size 32m \
    --volumeName "$APP_NAME" \
    --fs APFS \
    "$RW_DMG" >/dev/null
  echo "Mounting DMG to copy files & style Finder window…"
  MOUNT_DIR="$(diskutil image attach --mountOptions rw "$RW_DMG" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')"
  if [[ -z "$MOUNT_DIR" || ! -d "$MOUNT_DIR" ]]; then
    echo "Error: Failed to mount $RW_DMG" >&2
    exit 1
  fi
  ditto "$STAGE_DIR" "$MOUNT_DIR"
else
  hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$STAGE_DIR" \
    -ov \
    -format UDRW \
    -fs HFS+ \
    -fsargs "-c c=64,a=16,e=16" \
    "$RW_DMG" >/dev/null
  echo "Mounting DMG to style Finder window…"
  MOUNT_DIR="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG" | awk -F'\t' '/\/Volumes\// {print $NF; exit}')"
  if [[ -z "$MOUNT_DIR" || ! -d "$MOUNT_DIR" ]]; then
    echo "Error: Failed to mount $RW_DMG" >&2
    exit 1
  fi
fi
VOL_NAME="$(basename "$MOUNT_DIR")"

if command -v SetFile >/dev/null 2>&1; then
  SetFile -a V "$MOUNT_DIR/.background" || true
fi

# Style the Finder window layout using AppleScript
osascript <<APPLESCRIPT
tell application "Finder"
  tell disk "$VOL_NAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {240, 180, 860, 608}
    set viewOptions to the icon view options of container window
    set arrangement of viewOptions to not arranged
    set icon size of viewOptions to 112
    set text size of viewOptions to 12
    set background picture of viewOptions to file ".background:dmg-background.png"
    set position of item "$APP_NAME.app" of container window to {170, 192}
    set position of item "Applications" of container window to {450, 192}
    set position of item "INSTALL.txt" of container window to {310, 312}
    close
    open
    update without registering applications
    delay 2
  end tell
end tell
APPLESCRIPT

# Set custom volume icon after Finder flushes .DS_Store
if [[ -f "$VOL_ICON" ]]; then
  cp "$VOL_ICON" "$MOUNT_DIR/.VolumeIcon.icns"
  if command -v SetFile >/dev/null 2>&1; then
    SetFile -a C "$MOUNT_DIR" || true
    SetFile -a V "$MOUNT_DIR/.VolumeIcon.icns" || true
  fi
fi

sync
diskutil eject "$MOUNT_DIR" >/dev/null 2>&1 || hdiutil detach "$MOUNT_DIR" >/dev/null
MOUNT_DIR=""

echo "Compressing final DMG…"
rm -f "$DMG_OUT"
if diskutil image create --help >/dev/null 2>&1; then
  diskutil image create from --format UDZO "$RW_DMG" "$DMG_OUT" >/dev/null
else
  hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG_OUT" >/dev/null
fi

echo "Created $DMG_OUT successfully!"
ls -lh "$DMG_OUT"
