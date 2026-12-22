import Foundation
import AppKit
import ImageIO
import CoreImage
import PDFKit
import UniformTypeIdentifiers

public enum ImageConverter {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    public static func convert(
        item: DroppedItem,
        to target: FileFormat,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        onProgress(0.15, "Decoding image…")

        // Animated GIF -> Animated WebP via gif2webp
        if item.detectedFormat == .gif && item.isAnimated && target == .webp,
           let gif2webp = ToolLocator.url(for: .gif2webp) {
            onProgress(0.4, "Converting animated GIF to WebP…")
            let destURL = options.destinationURL(for: item.url, targetFormat: .webp)
            try await AtomicOutput.produce(at: destURL) { tempURL in
                var args = ["-m", "4", "-q", "\(options.quality.webpQuality)"]
                if options.quality == .lossless {
                    args = ["-m", "6", "-q", "100"]
                } else {
                    args.append("-mixed")
                }
                args.append(contentsOf: [item.url.path, "-o", tempURL.path])
                let res = try await ProcessRunner.run(executable: gif2webp, arguments: args)
                guard res.exitCode == 0 else {
                    throw ConversionError.processFailed("gif2webp failed: \(res.stderr)")
                }
            }
            onProgress(1.0, nil)
            return [destURL]
        }

        // Animated WebP -> Animated GIF via ImageIO multi-frame copy
        if item.detectedFormat == .webp && item.isAnimated && target == .gif {
            let destURL = options.destinationURL(for: item.url, targetFormat: .gif)
            try convertAnimatedImageToGIF(sourceURL: item.url, destURL: destURL, options: options)
            onProgress(1.0, nil)
            return [destURL]
        }

        // SVG -> PNG data via WebKit, then convert to final format
        if item.detectedFormat == .svg {
            let baseSize = safeSVGSize(item.pixelSize)
            let baseW = max(1, Int(min(8192, baseSize.width.rounded())))
            let baseH = max(1, Int(min(8192, baseSize.height.rounded())))
            let scaled = options.resize.targetPixelSize(for: baseW, height: baseH)
            let targetSize = CGSize(width: max(64, scaled.width), height: max(64, scaled.height))
            onProgress(0.35, "Rendering SVG…")
            let pngData = try await WebKitRenderer.shared.renderSVGToPNG(svgURL: item.url, targetSize: targetSize)

            let destURL = options.destinationURL(for: item.url, targetFormat: target)
            if target == .png && options.resize == .original {
                try pngData.write(to: destURL, options: .atomic)
                onProgress(1.0, nil)
                return [destURL]
            }
            guard let src = CGImageSourceCreateWithData(pngData as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                throw ConversionError.processFailed("Failed to decode rendered SVG.")
            }
            onProgress(0.65, "Encoding \(target.shortName)…")
            try await writeCGImage(cgImage, to: destURL, format: target, options: options)
            onProgress(1.0, nil)
            return [destURL]
        }

        // Standard raster decode (respecting EXIF orientation)
        let cgImage = try loadOrientedCGImage(from: item.url)
        let resized = resizeIfNeeded(cgImage, resize: options.resize, targetFormat: target)
        let destURL = options.destinationURL(for: item.url, targetFormat: target)

        onProgress(0.6, "Encoding \(target.shortName)…")
        try await writeCGImage(resized, to: destURL, format: target, options: options)
        onProgress(1.0, nil)
        return [destURL]
    }

    public static func mergeToPDF(
        items: [DroppedItem],
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        guard let first = items.first else {
            throw ConversionError.invalidInput("No images provided to merge.")
        }
        let destURL = options.destinationURL(for: first.url, targetFormat: .pdf, suffix: items.count > 1 ? "_merged" : nil)
        let pdfDoc = PDFDocument()

        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            onProgress(Double(index) / Double(max(1, items.count)), "Adding page \(index + 1) of \(items.count)…")

            let nsImage: NSImage
            if item.detectedFormat == .svg {
                let baseSize = safeSVGSize(item.pixelSize)
                let pngData = try await WebKitRenderer.shared.renderSVGToPNG(svgURL: item.url, targetSize: baseSize)
                guard let img = NSImage(data: pngData) else { continue }
                nsImage = img
            } else {
                let cg = try loadOrientedCGImage(from: item.url)
                let resized = resizeIfNeeded(cg, resize: options.resize, targetFormat: .pdf)
                nsImage = NSImage(cgImage: resized, size: NSSize(width: resized.width, height: resized.height))
            }

            if let page = PDFPage(image: nsImage) {
                pdfDoc.insert(page, at: pdfDoc.pageCount)
            }
        }

        let tempURL = AtomicOutput.temporaryURL(for: destURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        guard pdfDoc.pageCount > 0, pdfDoc.write(to: tempURL) else {
            throw ConversionError.processFailed("Failed to create merged PDF document.")
        }
        try AtomicOutput.commit(temporaryURL: tempURL, to: destURL)
        onProgress(1.0, nil)
        return [destURL]
    }

    // MARK: - Helpers

    private static func safeSVGSize(_ raw: CGSize?) -> CGSize {
        let fallback = CGSize(width: 1024, height: 1024)
        guard let raw,
              raw.width.isFinite, raw.height.isFinite,
              raw.width > 0, raw.height > 0 else { return fallback }
        return CGSize(width: min(8192, raw.width), height: min(8192, raw.height))
    }

    public static func loadOrientedCGImage(from url: URL) throws -> CGImage {
        if let ci = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]),
           let cg = ciContext.createCGImage(ci, from: ci.extent) {
            return cg
        }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw ConversionError.invalidInput("Unable to decode image file '\(url.lastPathComponent)'.")
        }
        return cg
    }

    private static func resizeIfNeeded(_ image: CGImage, resize: ResizeOption, targetFormat: FileFormat) -> CGImage {
        let target = resize.targetPixelSize(for: image.width, height: image.height)

        // Windows ICO in ImageIO requires standard square dimensions <= 256x256
        if targetFormat == .ico {
            let longest = max(target.width, target.height)
            let standardSizes = [16, 32, 48, 64, 128, 256]
            let side = standardSizes.first(where: { $0 >= longest }) ?? 256
            return scaleCGImage(image, width: side, height: side, aspectFitOnSquare: true) ?? image
        }

        guard target.width != image.width || target.height != image.height else {
            return image
        }
        return scaleCGImage(image, width: target.width, height: target.height, aspectFitOnSquare: false) ?? image
    }

    private static func scaleCGImage(_ image: CGImage, width: Int, height: Int, aspectFitOnSquare: Bool) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.interpolationQuality = .high
        if aspectFitOnSquare {
            let scale = min(Double(width) / Double(image.width), Double(height) / Double(image.height))
            let drawW = Double(image.width) * scale
            let drawH = Double(image.height) * scale
            let drawX = (Double(width) - drawW) / 2.0
            let drawY = (Double(height) - drawH) / 2.0
            ctx.draw(image, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
        } else {
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return ctx.makeImage()
    }

    private static func flattenAlphaOntoWhite(_ image: CGImage) -> CGImage {
        let alpha = image.alphaInfo
        let hasAlpha = (alpha == .first || alpha == .last || alpha == .premultipliedFirst || alpha == .premultipliedLast)
        guard hasAlpha else { return image }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return image }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage() ?? image
    }

    public static func writeCGImage(
        _ image: CGImage,
        to destURL: URL,
        format: FileFormat,
        options: ConversionOptions
    ) async throws {
        if format == .webp {
            try await encodeWebP(image, to: destURL, options: options)
            return
        }

        if format == .icns {
            try await encodeICNS(image, to: destURL)
            return
        }

        if format == .pdf {
            let nsImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            let pdf = PDFDocument()
            if let page = PDFPage(image: nsImage) {
                pdf.insert(page, at: 0)
            }
            let tempURL = AtomicOutput.temporaryURL(for: destURL)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            guard pdf.write(to: tempURL) else {
                throw ConversionError.processFailed("Failed to write PDF.")
            }
            try AtomicOutput.commit(temporaryURL: tempURL, to: destURL)
            return
        }

        guard let uti = format.imageIOTypeIdentifier else {
            throw ConversionError.unsupportedConversion(from: .png, to: format)
        }

        let finalImage: CGImage
        if format == .jpg || format == .bmp {
            finalImage = flattenAlphaOntoWhite(image)
        } else {
            finalImage = image
        }

        let tempURL = AtomicOutput.temporaryURL(for: destURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        guard let dest = CGImageDestinationCreateWithURL(tempURL as CFURL, uti as CFString, 1, nil) else {
            throw ConversionError.processFailed("ImageIO could not create destination for \(format.shortName).")
        }

        var props: [CFString: Any] = [:]
        if format == .jpg || format == .avif || format == .heic || format == .jp2 {
            props[kCGImageDestinationLossyCompressionQuality] = options.quality.imageCompressionQuality
        }
        CGImageDestinationAddImage(dest, finalImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw ConversionError.processFailed("ImageIO failed finalizing \(format.shortName) output.")
        }
        try AtomicOutput.commit(temporaryURL: tempURL, to: destURL)
    }

    private static func encodeWebP(_ image: CGImage, to destURL: URL, options: ConversionOptions) async throws {
        let cwebp = try ToolLocator.require(.cwebp)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reform_webp_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let tmpPNG = tmpDir.appendingPathComponent("input.png")
        guard let dest = CGImageDestinationCreateWithURL(tmpPNG as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw ConversionError.processFailed("Failed to stage temporary PNG for WebP conversion.")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw ConversionError.processFailed("Failed writing temporary PNG.")
        }

        try await AtomicOutput.produce(at: destURL) { tempURL in
            var args = ["-mt", "-af"]
            if options.quality == .lossless {
                args.append("-lossless")
            } else {
                args.append(contentsOf: ["-q", "\(options.quality.webpQuality)"])
            }
            args.append(contentsOf: [tmpPNG.path, "-o", tempURL.path])

            let res = try await ProcessRunner.run(executable: cwebp, arguments: args)
            guard res.exitCode == 0 else {
                throw ConversionError.processFailed("cwebp failed: \(res.stderr)")
            }
        }
    }

    private static func encodeICNS(_ image: CGImage, to destURL: URL) async throws {
        let iconutil = try ToolLocator.require(.iconutil)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reform_icns_\(UUID().uuidString)")
        let iconset = tmpDir.appendingPathComponent("AppIcon.iconset")
        try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let entries: [(String, Int)] = [
            ("icon_16x16.png", 16),
            ("icon_16x16@2x.png", 32),
            ("icon_32x32.png", 32),
            ("icon_32x32@2x.png", 64),
            ("icon_128x128.png", 128),
            ("icon_128x128@2x.png", 256),
            ("icon_256x256.png", 256),
            ("icon_256x256@2x.png", 512),
            ("icon_512x512.png", 512),
            ("icon_512x512@2x.png", 1024)
        ]

        for (filename, px) in entries {
            guard let scaled = scaleCGImage(image, width: px, height: px, aspectFitOnSquare: true),
                  let dest = CGImageDestinationCreateWithURL(iconset.appendingPathComponent(filename) as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                continue
            }
            CGImageDestinationAddImage(dest, scaled, nil)
            CGImageDestinationFinalize(dest)
        }

        try await AtomicOutput.produce(at: destURL) { tempURL in
            let res = try await ProcessRunner.run(executable: iconutil, arguments: ["-c", "icns", iconset.path, "-o", tempURL.path])
            guard res.exitCode == 0 else {
                throw ConversionError.processFailed("iconutil failed: \(res.stderr)")
            }
        }
    }

    private static func convertAnimatedImageToGIF(sourceURL: URL, destURL: URL, options: ConversionOptions) throws {
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil) else {
            throw ConversionError.invalidInput("Unable to open animated image.")
        }
        let count = CGImageSourceGetCount(source)
        let tempURL = AtomicOutput.temporaryURL(for: destURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        guard let dest = CGImageDestinationCreateWithURL(tempURL as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw ConversionError.processFailed("Failed to create GIF destination.")
        }

        let fileProps: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ]
        CGImageDestinationSetProperties(dest, fileProps as CFDictionary)

        for i in 0..<count {
            guard let frame = CGImageSourceCreateImageAtIndex(source, i, nil) else { continue }
            let resized = resizeIfNeeded(frame, resize: options.resize, targetFormat: .gif)
            var delay = 0.08
            if let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any] {
                if let webpDict = props[kCGImagePropertyWebPDictionary] as? [CFString: Any],
                   let d = (webpDict[kCGImagePropertyWebPUnclampedDelayTime] as? Double) ?? (webpDict[kCGImagePropertyWebPDelayTime] as? Double),
                   d > 0 {
                    delay = d
                } else if let gifDict = props[kCGImagePropertyGIFDictionary] as? [CFString: Any],
                          let d = (gifDict[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gifDict[kCGImagePropertyGIFDelayTime] as? Double),
                          d > 0 {
                    delay = d
                }
            }
            let frameProps: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: max(0.02, delay)]
            ]
            CGImageDestinationAddImage(dest, resized, frameProps as CFDictionary)
        }

        guard CGImageDestinationFinalize(dest) else {
            throw ConversionError.processFailed("Failed to finalize animated GIF.")
        }
        try AtomicOutput.commit(temporaryURL: tempURL, to: destURL)
    }
}
