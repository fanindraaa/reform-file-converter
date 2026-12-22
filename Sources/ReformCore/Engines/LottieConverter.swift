import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum LottieConverter {
    public static func convert(
        item: DroppedItem,
        to target: FileFormat,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        // Lottie JSON -> Data formats (YAML, PLIST, XML, TXT, etc.)
        if item.detectedFormat == .lottieJson && target.category == .data && target != .json && target != .lottieJson {
            return try await DataConverter.convert(item: item, to: target, options: options, onProgress: onProgress)
        }

        // .lottie -> .json
        if item.detectedFormat == .lottie && (target == .json || target == .lottieJson) {
            onProgress(0.3, "Extracting Lottie JSON…")
            let extracted = try await extractLottieJSON(fromDotLottie: item.url)
            let destURL = options.destinationURL(for: item.url, targetFormat: .json)
            if options.quality != .compact,
               let data = extracted.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]) {
                try pretty.write(to: destURL, options: .atomic)
            } else {
                try extracted.write(to: destURL, atomically: true, encoding: .utf8)
            }
            onProgress(1.0, nil)
            return [destURL]
        }

        // Lottie JSON -> .lottie
        if item.detectedFormat == .lottieJson && target == .lottie {
            return try await packDotLottie(fromJSON: item.url, options: options, onProgress: onProgress)
        }

        // Lottie (.lottie or .lottieJson) -> PNG / GIF / WebP / MP4 / MOV / WebM
        onProgress(0.05, "Preparing Lottie animation…")
        let jsonString: String
        if item.detectedFormat == .lottie {
            jsonString = try await extractLottieJSON(fromDotLottie: item.url)
        } else {
            jsonString = try String(contentsOf: item.url, encoding: .utf8)
        }

        guard let data = jsonString.data(using: .utf8),
              let jsonObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let meta = FormatDetector.extractLottieMeta(from: jsonObj) else {
            throw ConversionError.invalidInput("Invalid Lottie animation data in '\(item.fileName)'.")
        }

        var scaled = options.resize.targetPixelSize(for: Int(meta.size.width), height: Int(meta.size.height))
        // Ensure even dimensions for video encoders
        if target == .mp4 || target == .mov || target == .webm {
            scaled.width = max(16, (scaled.width / 2) * 2)
            scaled.height = max(16, (scaled.height / 2) * 2)
        }

        // Single-frame PNG output
        if target == .png {
            let destURL = options.destinationURL(for: item.url, targetFormat: .png)
            let box = DataBox()
            try await WebKitRenderer.shared.renderLottieFrames(
                lottieJSONString: jsonString,
                width: scaled.width,
                height: scaled.height,
                fps: 1.0 / max(0.5, meta.duration),
                totalDuration: max(0.5, meta.duration),
                singleFrame: true
            ) { _, _, pngData in
                box.setSingle(pngData)
            }
            guard let png = box.single else {
                throw ConversionError.processFailed("Failed rendering Lottie PNG frame.")
            }
            try png.write(to: destURL, options: .atomic)
            onProgress(1.0, nil)
            return [destURL]
        }

        // Multi-frame animation rendering
        let targetFPS: Double
        switch target {
        case .gif, .webp:
            targetFPS = min(meta.fps, Double(options.quality.gifFPS))
        default:
            targetFPS = options.quality == .high || options.quality == .lossless
                ? min(meta.fps, 60.0)
                : min(meta.fps, 30.0)
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reform_lottie_frames_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let urlBox = URLBox()
        try await WebKitRenderer.shared.renderLottieFrames(
            lottieJSONString: jsonString,
            width: scaled.width,
            height: scaled.height,
            fps: targetFPS,
            totalDuration: meta.duration
        ) { index, total, pngData in
            let url = tmpDir.appendingPathComponent(String(format: "frame_%05d.png", index))
            try pngData.write(to: url)
            urlBox.append(url)
            let renderProg = 0.08 + (0.62 * Double(index + 1) / Double(max(1, total)))
            onProgress(renderProg, "Rendering frame \(index + 1)/\(total)…")
        }

        let frameURLs = urlBox.all()

        guard !frameURLs.isEmpty else {
            throw ConversionError.processFailed("No Lottie frames were rendered.")
        }

        let destURL = options.destinationURL(for: item.url, targetFormat: target)
        let tempOutput = AtomicOutput.temporaryURL(for: destURL)
        defer { try? FileManager.default.removeItem(at: tempOutput) }
        onProgress(0.75, "Encoding \(target.shortName)…")

        switch target {
        case .webp:
            if let img2webp = ToolLocator.url(for: .img2webp) {
                let delayMs = max(16, Int((1000.0 / targetFPS).rounded()))
                var args = ["-loop", "0"]
                if options.quality == .lossless {
                    args.append(contentsOf: ["-lossless", "-d", "\(delayMs)"])
                } else {
                    args.append(contentsOf: ["-mixed", "-lossy", "-q", "\(options.quality.webpQuality)", "-d", "\(delayMs)"])
                }
                for f in frameURLs { args.append(f.path) }
                args.append(contentsOf: ["-o", tempOutput.path])
                let res = try await ProcessRunner.run(executable: img2webp, arguments: args)
                guard res.exitCode == 0 else {
                    throw ConversionError.processFailed("img2webp failed: \(res.stderr)")
                }
            } else {
                let ffmpeg = try ToolLocator.require(.ffmpeg)
                let pattern = tmpDir.appendingPathComponent("frame_%05d.png").path
                let res = try await ProcessRunner.run(
                    executable: ffmpeg,
                    arguments: ["-y", "-hide_banner", "-loglevel", "error", "-nostdin", "-framerate", "\(targetFPS)", "-protocol_whitelist", "file,crypto,data", "-i", pattern, "-loop", "0", tempOutput.path]
                )
                guard res.exitCode == 0 else {
                    throw ConversionError.processFailed("FFmpeg WebP failed: \(res.stderr)")
                }
            }

        case .gif:
            let ffmpeg = try ToolLocator.require(.ffmpeg)
            let pattern = tmpDir.appendingPathComponent("frame_%05d.png").path
            let filter = "split[s0][s1];[s0]palettegen=reserve_transparent=1:stats_mode=diff[p];[s1][p]paletteuse=dither=bayer:bayer_scale=5:alpha_threshold=128"
            let res = try await ProcessRunner.run(
                executable: ffmpeg,
                arguments: ["-y", "-hide_banner", "-loglevel", "error", "-nostdin", "-framerate", String(format: "%.2f", targetFPS), "-protocol_whitelist", "file,crypto,data", "-i", pattern, "-vf", filter, "-loop", "0", tempOutput.path]
            )
            guard res.exitCode == 0 else {
                throw ConversionError.processFailed("FFmpeg GIF failed: \(res.stderr)")
            }

        case .webm:
            let ffmpeg = try ToolLocator.require(.ffmpeg)
            let pattern = tmpDir.appendingPathComponent("frame_%05d.png").path
            let res = try await ProcessRunner.run(
                executable: ffmpeg,
                arguments: [
                    "-y", "-hide_banner", "-loglevel", "error", "-nostdin",
                    "-framerate", String(format: "%.2f", targetFPS),
                    "-protocol_whitelist", "file,crypto,data",
                    "-i", pattern,
                    "-c:v", "libvpx-vp9",
                    "-crf", "\(options.quality.vp9CRF)",
                    "-b:v", "0",
                    "-pix_fmt", "yuva420p",
                    "-auto-alt-ref", "0",
                    tempOutput.path
                ]
            )
            guard res.exitCode == 0 else {
                throw ConversionError.processFailed("FFmpeg WebM failed: \(res.stderr)")
            }

        case .mp4:
            let ffmpeg = try ToolLocator.require(.ffmpeg)
            let pattern = tmpDir.appendingPathComponent("frame_%05d.png").path
            // Composite transparent Lottie onto a crisp white background for opaque H.264 MP4
            let filter = "color=c=white:s=\(scaled.width)x\(scaled.height)[bg];[bg][0:v]overlay=shortest=1:format=auto,format=yuv420p"
            let res = try await ProcessRunner.run(
                executable: ffmpeg,
                arguments: [
                    "-y", "-hide_banner", "-loglevel", "error", "-nostdin",
                    "-framerate", String(format: "%.2f", targetFPS),
                    "-protocol_whitelist", "file,crypto,data",
                    "-i", pattern,
                    "-filter_complex", filter,
                    "-c:v", "libx264",
                    "-crf", "\(options.quality.h264CRF)",
                    "-pix_fmt", "yuv420p",
                    "-movflags", "+faststart",
                    tempOutput.path
                ]
            )
            guard res.exitCode == 0 else {
                throw ConversionError.processFailed("FFmpeg MP4 failed: \(res.stderr)")
            }

        case .mov:
            let ffmpeg = try ToolLocator.require(.ffmpeg)
            let pattern = tmpDir.appendingPathComponent("frame_%05d.png").path
            if options.quality == .lossless {
                let res = try await ProcessRunner.run(
                    executable: ffmpeg,
                    arguments: [
                        "-y", "-hide_banner", "-loglevel", "error", "-nostdin",
                        "-framerate", String(format: "%.2f", targetFPS),
                        "-protocol_whitelist", "file,crypto,data",
                        "-i", pattern,
                        "-c:v", "prores_ks",
                        "-profile:v", "4",
                        "-pix_fmt", "yuva444p10le",
                        tempOutput.path
                    ]
                )
                guard res.exitCode == 0 else {
                    throw ConversionError.processFailed("FFmpeg MOV failed: \(res.stderr)")
                }
            } else {
                let filter = "color=c=white:s=\(scaled.width)x\(scaled.height)[bg];[bg][0:v]overlay=shortest=1:format=auto,format=yuv420p"
                let res = try await ProcessRunner.run(
                    executable: ffmpeg,
                    arguments: [
                        "-y", "-hide_banner", "-loglevel", "error", "-nostdin",
                        "-framerate", String(format: "%.2f", targetFPS),
                        "-protocol_whitelist", "file,crypto,data",
                        "-i", pattern,
                        "-filter_complex", filter,
                        "-c:v", "libx264",
                        "-crf", "\(options.quality.h264CRF)",
                        "-pix_fmt", "yuv420p",
                        "-movflags", "+faststart",
                        tempOutput.path
                    ]
                )
                guard res.exitCode == 0 else {
                    throw ConversionError.processFailed("FFmpeg MOV failed: \(res.stderr)")
                }
            }

        default:
            throw ConversionError.unsupportedConversion(from: item.detectedFormat, to: target)
        }

        try AtomicOutput.commit(temporaryURL: tempOutput, to: destURL)
        onProgress(1.0, nil)
        return [destURL]
    }

    // MARK: - dotLottie Archive Pack / Unpack

    public static func extractLottieJSON(fromDotLottie url: URL) async throws -> String {
        let unzip = try ToolLocator.require(.unzip)
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reform_unzip_lottie_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // Validate the archive before unpacking so zip bombs / symlink attacks never reach disk.
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let archiveBytes = (attrs[.size] as? NSNumber)?.int64Value,
           archiveBytes > 500 * 1024 * 1024 {
            throw ConversionError.invalidInput("Archive is too large to unpack.")
        }
        try await validateArchiveBeforeExtraction(url: url, unzip: unzip)

        let res = try await ProcessRunner.run(executable: unzip, arguments: ["-q", "-o", url.path, "-d", tmpDir.path])
        guard res.exitCode == 0 else {
            throw ConversionError.invalidInput("Failed unpacking .lottie archive: \(res.stderr)")
        }
        try validateExtractedArchive(root: tmpDir)

        // Locate animation JSON from manifest.json (supports dotLottie v1 & v2)
        var animFileURL: URL?
        if let safeManifestURL = containedURL(relativePath: "manifest.json", in: tmpDir),
           let manifestData = try? Data(contentsOf: safeManifestURL),
           let manifest = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
           let animations = manifest["animations"] as? [[String: Any]],
           let firstAnim = animations.first {
            if let fileRel = firstAnim["file"] as? String {
                animFileURL = containedURL(relativePath: fileRel, in: tmpDir)
            }
            if animFileURL == nil, let animID = firstAnim["id"] as? String {
                animFileURL = containedURL(relativePath: "a/\(animID).json", in: tmpDir)
                    ?? containedURL(relativePath: "animations/\(animID).json", in: tmpDir)
            }
        }

        if animFileURL == nil {
            for folder in ["a", "animations"] {
                let dir = tmpDir.appendingPathComponent(folder)
                if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil),
                   let firstJSON = files.first(where: { $0.pathExtension == "json" && isContainedRegularFile($0, in: tmpDir) }) {
                    animFileURL = firstJSON
                    break
                }
            }
        }

        guard let foundURL = animFileURL, isContainedRegularFile(foundURL, in: tmpDir) else {
            throw ConversionError.invalidInput("No animation JSON found inside '\(url.lastPathComponent)'.")
        }

        let rawData = try Data(contentsOf: foundURL)
        guard var animObj = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any] else {
            throw ConversionError.invalidInput("Animation inside '\(url.lastPathComponent)' is not valid Lottie JSON.")
        }

        // Inline external image assets (i/ or images/) if present
        if var assets = animObj["assets"] as? [[String: Any]] {
            var changed = false
            for idx in assets.indices {
                if let p = assets[idx]["p"] as? String, !p.hasPrefix("data:") {
                    let u = (assets[idx]["u"] as? String) ?? ""
                    let candidatePaths = [
                        u.isEmpty ? p : "\(u)/\(p)",
                        "images/\(p)",
                        "i/\(p)"
                    ]
                    if let imgURL = candidatePaths.compactMap({ containedURL(relativePath: $0, in: tmpDir) }).first,
                       let imgData = try? Data(contentsOf: imgURL) {
                        let ext = imgURL.pathExtension.lowercased()
                        let mime = ext == "jpg" || ext == "jpeg" ? "image/jpeg" : (ext == "webp" ? "image/webp" : "image/png")
                        assets[idx]["u"] = ""
                        assets[idx]["p"] = "data:\(mime);base64,\(imgData.base64EncodedString())"
                        assets[idx]["e"] = 1
                        changed = true
                    }
                }
            }
            if changed {
                animObj["assets"] = assets
            }
        }

        let finalData = try JSONSerialization.data(withJSONObject: animObj, options: [])
        return String(data: finalData, encoding: .utf8) ?? "{}"
    }

    private static func packDotLottie(
        fromJSON jsonURL: URL,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        let zip = try ToolLocator.require(.zip)
        let stem = jsonURL.deletingPathExtension().lastPathComponent
        // Keep the archive id strictly to filename-safe ASCII (prevents path traversal via odd file names).
        let allowedID = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        var cleanID = ""
        for scalar in stem.unicodeScalars {
            if allowedID.contains(scalar) {
                cleanID.unicodeScalars.append(scalar)
            } else {
                cleanID.append("_")
            }
        }
        if cleanID.isEmpty { cleanID = "animation" }
        if cleanID.count > 80 { cleanID = String(cleanID.prefix(80)) }
        let destURL = options.destinationURL(for: jsonURL, targetFormat: .lottie)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reform_pack_lottie_\(UUID().uuidString)")
        let animDir = tmpDir.appendingPathComponent("animations")
        try FileManager.default.createDirectory(at: animDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let animJSONURL = animDir.appendingPathComponent("\(cleanID).json").standardizedFileURL
        guard animJSONURL.path.hasPrefix(animDir.standardizedFileURL.path + "/") else {
            throw ConversionError.invalidInput("Invalid file name for Lottie packaging.")
        }

        onProgress(0.35, "Building dotLottie manifest…")
        let manifest: [String: Any] = [
            "version": "1.0",
            "generator": "Reform",
            "animations": [
                [
                    "id": cleanID,
                    "loop": true,
                    "speed": 1.0,
                    "direction": 1
                ]
            ]
        ]
        let manifestData = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted])
        try manifestData.write(to: tmpDir.appendingPathComponent("manifest.json"))

        let jsonData = try Data(contentsOf: jsonURL)
        try jsonData.write(to: animJSONURL)

        let tmpZip = AtomicOutput.temporaryURL(for: destURL)
        defer { try? FileManager.default.removeItem(at: tmpZip) }

        onProgress(0.7, "Packaging .lottie archive…")
        let res = try await ProcessRunner.run(
            executable: zip,
            arguments: ["-q", "-r", "-X", tmpZip.path, "manifest.json", "animations"],
            currentDirectory: tmpDir
        )
        guard res.exitCode == 0 else {
            throw ConversionError.processFailed("zip failed: \(res.stderr)")
        }

        try AtomicOutput.commit(temporaryURL: tmpZip, to: destURL)
        onProgress(1.0, nil)
        return [destURL]
    }

    // MARK: - Archive Containment Helpers

    /// Returns true only when `url` resolves (including symlinks) to a regular file
    /// strictly inside `root`. Prevents archive path traversal / symlink disclosure.
    private static func isContainedRegularFile(_ url: URL, in root: URL) -> Bool {
        let rootResolved = root.resolvingSymlinksInPath().standardizedFileURL.path
        let rootPrefix = rootResolved.hasSuffix("/") ? rootResolved : rootResolved + "/"
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path.hasPrefix(rootPrefix) else { return false }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let type = attrs[.type] as? FileAttributeType,
              type == .typeRegular else {
            return false
        }
        return true
    }

    /// Resolves a relative archive path safely inside `root`.
    private static func containedURL(relativePath: String, in root: URL) -> URL? {
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/"), !relativePath.contains("\0") else {
            return nil
        }
        let standardized = root.appendingPathComponent(relativePath).standardizedFileURL
        let rootStandardized = root.standardizedFileURL.path
        let rootPrefix = rootStandardized.hasSuffix("/") ? rootStandardized : rootStandardized + "/"
        guard standardized.path.hasPrefix(rootPrefix) else { return nil }
        guard FileManager.default.fileExists(atPath: standardized.path),
              isContainedRegularFile(standardized, in: root) else {
            return nil
        }
        return standardized
    }

    private static let maxArchiveEntries = 2000
    private static let maxArchiveBytes: Int64 = 200 * 1024 * 1024

    /// Inspects the archive listing before extraction: rejects path traversal names, symlink
    /// entries, too many entries, and zip bombs whose uncompressed size is too large.
    private static func validateArchiveBeforeExtraction(url: URL, unzip: URL) async throws {
        let namesRes = try await ProcessRunner.run(executable: unzip, arguments: ["-Z1", url.path])
        guard namesRes.exitCode == 0 else {
            throw ConversionError.invalidInput("Failed reading .lottie archive: \(namesRes.stderr)")
        }
        let names = namesRes.stdout.components(separatedBy: .newlines).filter { !$0.isEmpty }
        if names.count > maxArchiveEntries {
            throw ConversionError.invalidInput("Archive contains too many files.")
        }
        for name in names {
            if name.hasPrefix("/") || name.contains("\0") || name.split(separator: "/", omittingEmptySubsequences: false).contains("..") {
                throw ConversionError.invalidInput("Archive contains an unsafe file path.")
            }
        }

        let listingRes = try await ProcessRunner.run(executable: unzip, arguments: ["-Z", "-l", url.path])
        guard listingRes.exitCode == 0 else {
            throw ConversionError.invalidInput("Failed reading .lottie archive: \(listingRes.stderr)")
        }
        var entryCount = 0
        var totalBytes: Int64 = 0
        for line in listingRes.stdout.components(separatedBy: .newlines) {
            guard let first = line.first, "-dl?bcps".contains(first) else { continue }
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 4, let size = Int64(parts[3]) else { continue }
            if first == "l" {
                throw ConversionError.invalidInput("Archive contains unsupported symbolic links.")
            }
            entryCount += 1
            totalBytes += size
            if entryCount > maxArchiveEntries || totalBytes > maxArchiveBytes {
                throw ConversionError.invalidInput("Archive is too large to unpack.")
            }
        }
    }

    /// Rejects archives that contain symlinks or unpack to an unreasonable size (zip bombs).
    private static func validateExtractedArchive(root: URL) throws {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: Array(keys), options: []) else { return }
        var fileCount = 0
        var totalBytes: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: keys)
            if values?.isSymbolicLink == true {
                throw ConversionError.invalidInput("Archive contains unsupported symbolic links.")
            }
            if values?.isRegularFile == true {
                fileCount += 1
                totalBytes += Int64(values?.fileSize ?? 0)
                if fileCount > maxArchiveEntries || totalBytes > maxArchiveBytes {
                    throw ConversionError.invalidInput("Archive is too large to unpack.")
                }
            }
        }
    }
}

private final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _single: Data?

    var single: Data? {
        lock.lock()
        defer { lock.unlock() }
        return _single
    }

    func setSingle(_ data: Data) {
        lock.lock()
        _single = data
        lock.unlock()
    }
}

private final class URLBox: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []

    func append(_ url: URL) {
        lock.lock()
        urls.append(url)
        lock.unlock()
    }

    func all() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        return urls
    }
}
