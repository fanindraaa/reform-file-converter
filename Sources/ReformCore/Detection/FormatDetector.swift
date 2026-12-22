import Foundation
import ImageIO
import PDFKit
import AVFoundation

public enum FormatDetector {
    public static func inspect(url: URL) async -> DroppedItem? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
        // .rtfd is a package directory that counts as a single RTF document
        if isDir.boolValue && url.pathExtension.lowercased() != "rtfd" {
            return nil
        }

        let fileSize = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int64)
            ?? (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            ?? 0

        let ext = url.pathExtension.lowercased()
        var format = FileFormat.from(extension: ext)

        if format == .json {
            if let lottieMeta = detectLottieJSON(at: url) {
                return DroppedItem(
                    url: url,
                    fileSize: fileSize,
                    detectedFormat: .lottieJson,
                    isAnimated: true,
                    pixelSize: lottieMeta.size,
                    duration: lottieMeta.duration,
                    frameRate: lottieMeta.fps,
                    metadataSummary: lottieMeta.summary
                )
            }
        }

        if format == nil {
            format = sniffFormat(at: url)
        }

        guard let detected = format else {
            return nil
        }

        // Enrich metadata by category
        switch detected {
        case .lottie:
            if let meta = await inspectDotLottie(at: url) {
                return DroppedItem(
                    url: url,
                    fileSize: fileSize,
                    detectedFormat: .lottie,
                    isAnimated: true,
                    pixelSize: meta.size,
                    duration: meta.duration,
                    frameRate: meta.fps,
                    metadataSummary: meta.summary
                )
            }
            return DroppedItem(url: url, fileSize: fileSize, detectedFormat: .lottie, isAnimated: true, metadataSummary: "dotLottie animation")

        case .svg:
            let size = parseSVGSize(at: url)
            let summary = size.map { "\(Int($0.width))×\(Int($0.height)) · Vector" } ?? "Scalable Vector"
            return DroppedItem(url: url, fileSize: fileSize, detectedFormat: .svg, pixelSize: size, metadataSummary: summary)

        case .pdf:
            if let doc = PDFDocument(url: url) {
                let count = doc.pageCount
                let summary = count == 1 ? "1 page" : "\(count) pages"
                return DroppedItem(url: url, fileSize: fileSize, detectedFormat: .pdf, pageCount: count, metadataSummary: summary)
            }
            return DroppedItem(url: url, fileSize: fileSize, detectedFormat: .pdf)

        default:
            break
        }

        switch detected.category {
        case .image:
            let info = inspectImageMetadata(at: url)
            return DroppedItem(
                url: url,
                fileSize: fileSize,
                detectedFormat: detected,
                isAnimated: info.frameCount > 1,
                pixelSize: info.size,
                metadataSummary: info.summary
            )
        case .video, .audio:
            let info = await inspectMediaMetadata(at: url, isAudioOnly: detected.category == .audio)
            return DroppedItem(
                url: url,
                fileSize: fileSize,
                detectedFormat: detected,
                isAnimated: detected.category == .video,
                pixelSize: info.size,
                duration: info.duration,
                frameRate: info.fps,
                metadataSummary: info.summary
            )
        case .document:
            let summary = detected.subtitle
            return DroppedItem(url: url, fileSize: fileSize, detectedFormat: detected, metadataSummary: summary)
        case .data:
            let summary = detected.subtitle
            return DroppedItem(url: url, fileSize: fileSize, detectedFormat: detected, metadataSummary: summary)
        case .animation:
            return DroppedItem(url: url, fileSize: fileSize, detectedFormat: detected, isAnimated: true)
        }
    }

    // MARK: - Lottie JSON Detection

    public struct LottieMeta: Sendable {
        public let size: CGSize
        public let fps: Double
        public let duration: Double
        public let summary: String
    }

    public static func detectLottieJSON(at url: URL) -> LottieMeta? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let bytes = attrs[.size] as? Int64,
              bytes > 0, bytes < 50_000_000,
              let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return extractLottieMeta(from: obj)
    }

    public static func extractLottieMeta(from obj: [String: Any]) -> LottieMeta? {
        guard let layers = obj["layers"] as? [Any], !layers.isEmpty || obj["v"] != nil,
              let fr = (obj["fr"] as? NSNumber)?.doubleValue, fr.isFinite, fr > 0, fr <= 1000,
              let ip = (obj["ip"] as? NSNumber)?.doubleValue, ip.isFinite,
              let op = (obj["op"] as? NSNumber)?.doubleValue, op.isFinite, op > ip,
              let w = (obj["w"] as? NSNumber)?.doubleValue, w.isFinite, w > 0, w <= 8192,
              let h = (obj["h"] as? NSNumber)?.doubleValue, h.isFinite, h > 0, h <= 8192 else {
            return nil
        }
        let rawDuration = (op - ip) / fr
        guard rawDuration.isFinite, rawDuration > 0, rawDuration <= 3600 else { return nil }
        let duration = max(0.1, rawDuration)
        let summary = String(format: "%d×%d · %.0f fps · %.1fs", Int(w), Int(h), fr, duration)
        return LottieMeta(size: CGSize(width: w, height: h), fps: fr, duration: duration, summary: summary)
    }

    private static func inspectDotLottie(at url: URL) async -> LottieMeta? {
        guard let unzip = ToolLocator.url(for: .unzip) else { return nil }
        let listRes = try? await ProcessRunner.run(executable: unzip, arguments: ["-Z1", url.path])
        guard let listOut = listRes?.stdout else { return nil }
        let entries = listOut.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let animEntry = entries.first(where: { ($0.hasPrefix("a/") || $0.hasPrefix("animations/")) && $0.hasSuffix(".json") }) else {
            return nil
        }
        let jsonRes = try? await ProcessRunner.run(executable: unzip, arguments: ["-p", url.path, animEntry])
        guard let jsonString = jsonRes?.stdout,
              let data = jsonString.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return extractLottieMeta(from: obj)
    }

    // MARK: - Image Metadata

    private static func inspectImageMetadata(at url: URL) -> (size: CGSize?, frameCount: Int, summary: String?) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return (nil, 1, nil)
        }
        let count = CGImageSourceGetCount(source)
        var size: CGSize?
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? CGFloat,
           let h = props[kCGImagePropertyPixelHeight] as? CGFloat {
            let orientation = (props[kCGImagePropertyOrientation] as? UInt32) ?? 1
            if orientation >= 5 && orientation <= 8 {
                size = CGSize(width: h, height: w)
            } else {
                size = CGSize(width: w, height: h)
            }
        }
        var parts: [String] = []
        if let size {
            let w = Int(min(max(0, size.width.isFinite ? size.width : 0), 100_000_000))
            let h = Int(min(max(0, size.height.isFinite ? size.height : 0), 100_000_000))
            if w > 0 && h > 0 {
                parts.append("\(w)×\(h)")
            }
        }
        if count > 1 {
            parts.append("\(count) frames")
        }
        return (size, count, parts.isEmpty ? nil : parts.joined(separator: " · "))
    }

    private static func parseSVGSize(at url: URL) -> CGSize? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        let prefix = handle.readData(ofLength: 8192)
        try? handle.close()
        guard let text = String(data: prefix, encoding: .utf8) else { return nil }
        if let range = text.range(of: #"viewBox\s*=\s*["']([^"']+)["']"#, options: .regularExpression) {
            let sub = String(text[range])
            let nums = sub.components(separatedBy: CharacterSet(charactersIn: " ,\"'="))
                .compactMap { Double($0) }
            if nums.count >= 4 {
                let w = nums[2]
                let h = nums[3]
                if w.isFinite, h.isFinite, w > 0, h > 0, w <= 8192, h <= 8192 {
                    return CGSize(width: w, height: h)
                }
            }
        }
        return nil
    }

    // MARK: - Media Metadata (AVAsset + ffprobe)

    private static func inspectMediaMetadata(at url: URL, isAudioOnly: Bool) async -> (size: CGSize?, duration: TimeInterval?, fps: Double?, summary: String?) {
        // Prefer ffprobe when available because it handles WebM, MKV, OGG, Opus, FLV, etc. uniformly
        if let ffprobe = ToolLocator.url(for: .ffprobe) {
            if let probed = await probeWithFFProbe(ffprobe: ffprobe, url: url, isAudioOnly: isAudioOnly) {
                return probed
            }
        }

        let asset = AVURLAsset(url: url)
        let durationSeconds = (try? await asset.load(.duration)).map { CMTimeGetSeconds($0) }
        let duration = (durationSeconds?.isFinite == true && (durationSeconds ?? 0) > 0) ? durationSeconds : nil

        var pixelSize: CGSize?
        var fps: Double?
        if !isAudioOnly, let track = try? await asset.loadTracks(withMediaType: .video).first {
            if let natural = try? await track.load(.naturalSize),
               let transform = try? await track.load(.preferredTransform) {
                let transformed = natural.applying(transform)
                pixelSize = CGSize(width: abs(transformed.width), height: abs(transformed.height))
            }
            if let rate = try? await track.load(.nominalFrameRate), rate > 0 {
                fps = Double(rate)
            }
        }

        let summary = formatMediaSummary(duration: duration, size: pixelSize, isAudioOnly: isAudioOnly)
        return (pixelSize, duration, fps, summary)
    }

    private static func probeWithFFProbe(ffprobe: URL, url: URL, isAudioOnly: Bool) async -> (size: CGSize?, duration: TimeInterval?, fps: Double?, summary: String?)? {
        let args = [
            "-v", "quiet",
            "-protocol_whitelist", "file,crypto,data",
            "-print_format", "json",
            "-show_format",
            "-show_streams",
            url.path
        ]
        guard let res = try? await ProcessRunner.run(executable: ffprobe, arguments: args),
              res.exitCode == 0,
              let data = res.stdout.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        var duration: TimeInterval?
        if let fmt = json["format"] as? [String: Any],
           let durStr = fmt["duration"] as? String,
           let dur = Double(durStr), dur.isFinite, dur > 0 {
            duration = dur
        }

        var size: CGSize?
        var fps: Double?
        if !isAudioOnly, let streams = json["streams"] as? [[String: Any]] {
            if let vStream = streams.first(where: { ($0["codec_type"] as? String) == "video" }) {
                if let w = vStream["width"] as? Int, let h = vStream["height"] as? Int, w > 0, h > 0 {
                    size = CGSize(width: w, height: h)
                }
                if let rateStr = (vStream["avg_frame_rate"] as? String) ?? (vStream["r_frame_rate"] as? String) {
                    let parts = rateStr.split(separator: "/")
                    if parts.count == 2, let num = Double(parts[0]), let den = Double(parts[1]), num.isFinite, den.isFinite, den > 0 {
                        let rate = num / den
                        if rate.isFinite, rate > 0, rate <= 1000 { fps = rate }
                    } else if let direct = Double(rateStr), direct.isFinite, direct > 0, direct <= 1000 {
                        fps = direct
                    }
                }
                if duration == nil, let durStr = vStream["duration"] as? String, let dur = Double(durStr), dur.isFinite, dur > 0 {
                    duration = dur
                }
            }
        }

        let summary = formatMediaSummary(duration: duration, size: size, isAudioOnly: isAudioOnly)
        return (size, duration, fps, summary)
    }

    private static func formatMediaSummary(duration: TimeInterval?, size: CGSize?, isAudioOnly: Bool) -> String? {
        var parts: [String] = []
        if let d = duration, d.isFinite, d >= 0 {
            // Clamp before integer conversion: crafted media metadata can report enormous durations.
            let total = Int(min(d.rounded(), 359_999_999))
            let mins = total / 60
            let secs = total % 60
            parts.append(String(format: "%02d:%02d", mins, secs))
        }
        if let size, size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 {
            let w = Int(min(size.width, 100_000_000))
            let h = Int(min(size.height, 100_000_000))
            parts.append("\(w)×\(h)")
        } else if isAudioOnly && parts.isEmpty {
            parts.append("Audio")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Magic Byte Sniffing (Extensionless Files)

    private static func sniffFormat(at url: URL) -> FileFormat? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        let header = handle.readData(ofLength: 512)
        try? handle.close()
        guard !header.isEmpty else { return nil }

        let bytes = [UInt8](header)
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpg }
        if bytes.starts(with: Array("GIF87a".utf8)) || bytes.starts(with: Array("GIF89a".utf8)) { return .gif }
        if bytes.starts(with: Array("%PDF-".utf8)) { return .pdf }
        if bytes.starts(with: Array("BM".utf8)) { return .bmp }
        if bytes.starts(with: Array("fLaC".utf8)) { return .flac }
        if bytes.starts(with: Array("OggS".utf8)) { return .ogg }
        if bytes.starts(with: Array("ID3".utf8)) { return .mp3 }
        if bytes.count >= 12 && bytes[0...3].elementsEqual([0x52, 0x49, 0x46, 0x46]) {
            if bytes[8...11].elementsEqual("WEBP".utf8) { return .webp }
            if bytes[8...11].elementsEqual("WAVE".utf8) { return .wav }
            if bytes[8...11].elementsEqual("AVI ".utf8) { return .avi }
        }
        if bytes.count >= 12 && bytes[4...7].elementsEqual("ftyp".utf8) {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii) ?? ""
            if brand.hasPrefix("avif") || brand.hasPrefix("avis") { return .avif }
            if brand.hasPrefix("heic") || brand.hasPrefix("heix") || brand.hasPrefix("mif1") { return .heic }
            if brand.hasPrefix("qt") { return .mov }
            if brand.hasPrefix("M4A") { return .m4a }
            return .mp4
        }
        if let text = String(data: header, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if text.hasPrefix("<svg") { return .svg }
            if text.hasPrefix("<!DOCTYPE html") || text.hasPrefix("<html") { return .html }
            if text.hasPrefix("<?xml") { return .xml }
            if text.hasPrefix("{\\rtf") { return .rtf }
            if text.hasPrefix("{") || text.hasPrefix("[") {
                if detectLottieJSON(at: url) != nil { return .lottieJson }
                return .json
            }
        }
        return nil
    }
}
