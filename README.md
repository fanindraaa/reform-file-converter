![Reform](Sources/ReformCore/Resources/reform.webp)

# Reform

A lightweight, native macOS menu bar file converter inspired by [FileConverter](https://github.com/Tichau/FileConverter), designed to stay simple, fast, and unobtrusive in your menu bar.

## Features

- **Menu Bar Native**: Lives in your macOS menu bar (`LSUIElement`) - click to open, or drag files directly onto the menu bar icon.
- **Drop Files or Folders**: Drop single files, multiple files, or entire folders (automatically scanned and grouped).
- **Format Inspection**: Instantly identifies each file's current format, resolution, duration, frame rate, or page count, and shows compatible conversion targets.
- **Broad Format Support**:
  - **Images**: `PNG`, `JPG/JPEG`, `WebP` (static & animated), `AVIF`, `HEIC`, `GIF`, `SVG`, `TIFF`, `BMP`, `ICO`, `ICNS`, `JP2`, `TGA`, `EXR`, `PSD`, `JXL`, `RAW` (`DNG`, `CR2`, `CR3`, `NEF`, `ARW`, `RAF`, etc.), plus multi-image merge to `PDF`
  - **Video**: `MP4`, `MOV`, `WebM`, `MKV`, `AVI`, `OGV`, `FLV`, `WMV`, `MPEG` — convert between formats, create crisp `GIF` / animated `WebP`, extract audio tracks, or capture poster frames
  - **Audio**: `MP3`, `WAV`, `M4A`, `AAC`, `FLAC`, `OGG`, `Opus`, `AIFF`, `CAF`, `WMA`
  - **Lottie**: `.lottie` (dotLottie) ↔ Lottie `.json` ↔ `GIF`, animated `WebP`, `MP4`, `MOV`, `WebM`, `PNG`
  - **Documents**: `Word` (`DOCX`, `DOC`), `ODT`, `RTF`, `PDF` (render pages to images or extract text/docs), `Markdown`, `HTML`, `TXT`
  - **Structured Data**: `JSON` ↔ `YAML` ↔ `CSV` ↔ `TSV` ↔ `XML` ↔ `PLIST` ↔ `TOML` → `Markdown` / `HTML` / `PDF`
- **Built-in Controls**: Quality presets (`Compact`, `Balanced`, `High`, `Lossless`), resize presets, custom output folder or same-as-source, auto-rename vs overwrite, 1-click instant convert option, and Reveal in Finder / Copy output.

## Building & Running

```bash
# Build the .app bundle
./scripts/build_app.sh

# Launch Reform
open build/Reform.app
```

Optionally install into `/Applications`:

```bash
cp -R build/Reform.app /Applications/
```

## Running Tests

```bash
swift test
```

## Optional CLI Tools

Reform uses Apple's native frameworks (`ImageIO`, `PDFKit`, `WebKit`, `AVFoundation`, `textutil`, `iconutil`, `afconvert`) and bundles `lottie-web` offline. For video/audio and WebP encoding, it automatically discovers Homebrew binaries if installed:

- `ffmpeg` / `ffprobe` (`brew install ffmpeg`)
- `cwebp` / `gif2webp` / `img2webp` (`brew install webp`)
