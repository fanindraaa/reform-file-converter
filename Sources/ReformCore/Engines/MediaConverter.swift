import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum MediaConverter {
    public static func convert(
        item: DroppedItem,
        to target: FileFormat,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        // Animated WebP -> Video targets via ImageIO frame extraction
        if item.detectedFormat == .webp && item.isAnimated && target.category == .video {
            return try await convertAnimatedWebPToVideo(item: item, to: target, options: options, onProgress: onProgress)
        }

        // Video / GIF -> Animated WebP via ffmpeg frame extraction + img2webp
        if target == .webp {
            return try await convertToAnimatedWebP(item: item, options: options, onProgress: onProgress)
        }

        // Video -> single poster frame (PNG/JPG)
        if item.detectedFormat.category == .video && (target == .png || target == .jpg) {
            return try await extractPosterFrame(item: item, to: target, options: options, onProgress: onProgress)
        }

        // Standard FFmpeg conversion (or afconvert fallback for supported audio)
        if let ffmpeg = ToolLocator.url(for: .ffmpeg) {
            return try await runFFmpegConversion(
                ffmpeg: ffmpeg,
                inputURL: item.url,
                sourceFormat: item.detectedFormat,
                duration: item.duration,
                to: target,
                options: options,
                onProgress: onProgress
            )
        }

        // Fallback to macOS native afconvert for audio -> audio when ffmpeg is unavailable
        if item.detectedFormat.category == .audio && target.category == .audio,
           let afconvert = ToolLocator.url(for: .afconvert) {
            return try await runAFConvertFallback(afconvert: afconvert, item: item, to: target, options: options, onProgress: onProgress)
        }

        throw ConversionError.missingTool(name: "ffmpeg", hint: "Install via Homebrew: brew install ffmpeg")
    }

    // MARK: - FFmpeg Pipeline

    public static func runFFmpegConversion(
        ffmpeg: URL,
        inputURL: URL,
        sourceFormat: FileFormat,
        duration: TimeInterval?,
        to target: FileFormat,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        let destURL = options.destinationURL(for: inputURL, targetFormat: target)
        let tmpOut = AtomicOutput.temporaryURL(for: destURL)
        defer { try? FileManager.default.removeItem(at: tmpOut) }

        var args: [String] = [
            "-y",
            "-hide_banner",
            "-loglevel", "error",
            "-nostdin",
            "-progress", "pipe:1",
            "-nostats",
            "-protocol_whitelist", "file,crypto,data",
            "-i", inputURL.path
        ]

        args.append(contentsOf: buildFFmpegOutputArgs(sourceFormat: sourceFormat, target: target, options: options))
        args.append(tmpOut.path)

        onProgress(0.05, "Converting to \(target.shortName)…")

        let res = try await ProcessRunner.run(executable: ffmpeg, arguments: args) { line in
            if line.hasPrefix("out_time_us=") || line.hasPrefix("out_time_ms="),
               let duration, duration > 0,
               let raw = Double(line.split(separator: "=").last ?? "") {
                let seconds = raw / 1_000_000.0
                let frac = min(0.96, max(0.05, seconds / duration))
                onProgress(frac, nil)
            }
        }

        if res.exitCode != 0 {
            let errText = res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if errText.contains("Output file does not contain any stream") || errText.contains("matches no streams") {
                throw ConversionError.invalidInput("'\(inputURL.lastPathComponent)' does not contain an audio stream to extract.")
            }
            throw ConversionError.processFailed(errText.isEmpty ? "FFmpeg exited with code \(res.exitCode)." : errText)
        }

        try AtomicOutput.commit(temporaryURL: tmpOut, to: destURL)
        onProgress(1.0, nil)
        return [destURL]
    }

    private static func buildFFmpegOutputArgs(sourceFormat: FileFormat, target: FileFormat, options: ConversionOptions) -> [String] {
        let q = options.quality
        let scaleFilter = buildScaleFilter(resize: options.resize)

        switch target {
        case .mp4:
            var vf = scaleFilter.map { "\($0),scale=trunc(iw/2)*2:trunc(ih/2)*2" } ?? "scale=trunc(iw/2)*2:trunc(ih/2)*2"
            if sourceFormat == .gif || sourceFormat == .lottie || sourceFormat == .lottieJson {
                vf = "format=yuv420p," + vf
            }
            return [
                "-c:v", "libx264",
                "-preset", "medium",
                "-crf", "\(q.h264CRF)",
                "-pix_fmt", "yuv420p",
                "-vf", vf,
                "-c:a", "aac",
                "-b:a", "\(q.audioBitrateKbps)k",
                "-movflags", "+faststart"
            ]

        case .mov:
            let vf = scaleFilter.map { "\($0),scale=trunc(iw/2)*2:trunc(ih/2)*2" } ?? "scale=trunc(iw/2)*2:trunc(ih/2)*2"
            if q == .lossless {
                return [
                    "-c:v", "prores_ks",
                    "-profile:v", "4",
                    "-pix_fmt", "yuva444p10le",
                    "-vf", vf,
                    "-c:a", "pcm_s16le"
                ]
            }
            return [
                "-c:v", "libx264",
                "-preset", "medium",
                "-crf", "\(q.h264CRF)",
                "-pix_fmt", "yuv420p",
                "-vf", vf,
                "-c:a", "aac",
                "-b:a", "\(q.audioBitrateKbps)k",
                "-movflags", "+faststart"
            ]

        case .webm:
            let vf = scaleFilter.map { "\($0),scale=trunc(iw/2)*2:trunc(ih/2)*2" } ?? "scale=trunc(iw/2)*2:trunc(ih/2)*2"
            return [
                "-c:v", "libvpx-vp9",
                "-crf", "\(q.vp9CRF)",
                "-b:v", "0",
                "-row-mt", "1",
                "-pix_fmt", "yuv420p",
                "-vf", vf,
                "-c:a", "libopus",
                "-b:a", "\(min(192, q.audioBitrateKbps))k"
            ]

        case .mkv:
            let vf = scaleFilter.map { "\($0),scale=trunc(iw/2)*2:trunc(ih/2)*2" } ?? "scale=trunc(iw/2)*2:trunc(ih/2)*2"
            return [
                "-c:v", "libx264",
                "-crf", "\(q.h264CRF)",
                "-pix_fmt", "yuv420p",
                "-vf", vf,
                "-c:a", "aac",
                "-b:a", "\(q.audioBitrateKbps)k"
            ]

        case .avi:
            let vf = scaleFilter.map { "\($0),scale=trunc(iw/2)*2:trunc(ih/2)*2" } ?? "scale=trunc(iw/2)*2:trunc(ih/2)*2"
            return [
                "-c:v", "mpeg4",
                "-q:v", q == .compact ? "7" : (q == .balanced ? "4" : "2"),
                "-vf", vf,
                "-c:a", "libmp3lame",
                "-b:a", "\(q.audioBitrateKbps)k"
            ]

        case .gif:
            let fps = q.gifFPS
            var baseScale = "fps=\(fps)"
            if let s = scaleFilter {
                baseScale += ",\(s)"
            } else if let maxW = q.gifMaxWidth {
                baseScale += ",scale='min(\(maxW),iw)':-1:flags=lanczos"
            }
            let filter = "\(baseScale),split[s0][s1];[s0]palettegen=stats_mode=diff[p];[s1][p]paletteuse=dither=bayer:bayer_scale=5:diff_mode=rectangle"
            return ["-vf", filter, "-loop", "0"]

        // Audio outputs (also handles video -> audio extraction via -vn)
        case .mp3:
            return ["-vn", "-c:a", "libmp3lame", "-b:a", "\(q.audioBitrateKbps)k"]
        case .wav:
            return ["-vn", "-c:a", "pcm_s16le"]
        case .aiff:
            return ["-vn", "-c:a", "pcm_s16be"]
        case .m4a:
            if q == .lossless {
                return ["-vn", "-c:a", "alac"]
            }
            return ["-vn", "-c:a", "aac", "-b:a", "\(q.audioBitrateKbps)k", "-movflags", "+faststart"]
        case .aac:
            return ["-vn", "-c:a", "aac", "-b:a", "\(q.audioBitrateKbps)k", "-f", "adts"]
        case .flac:
            return ["-vn", "-c:a", "flac"]
        case .ogg:
            return ["-vn", "-c:a", "libopus", "-b:a", "\(min(256, q.audioBitrateKbps))k"]
        case .opus:
            return ["-vn", "-c:a", "libopus", "-b:a", "\(min(256, q.audioBitrateKbps))k"]
        case .caf:
            return ["-vn", "-c:a", "pcm_s16le"]
        default:
            return []
        }
    }

    private static func buildScaleFilter(resize: ResizeOption) -> String? {
        switch resize {
        case .original: return nil
        case .half: return "scale=trunc(iw/2):trunc(ih/2)"
        case .max1920: return "scale='min(1920,iw)':'min(1920,ih)':force_original_aspect_ratio=decrease"
        case .max1280: return "scale='min(1280,iw)':'min(1280,ih)':force_original_aspect_ratio=decrease"
        case .max800: return "scale='min(800,iw)':'min(800,ih)':force_original_aspect_ratio=decrease"
        }
    }

    // MARK: - Animated WebP <-> Video

    private static func convertToAnimatedWebP(
        item: DroppedItem,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        let ffmpeg = try ToolLocator.require(.ffmpeg)
        let img2webp = ToolLocator.url(for: .img2webp)
        let destURL = options.destinationURL(for: item.url, targetFormat: .webp)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reform_awebp_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fps = options.quality.gifFPS
        let framePattern = tmpDir.appendingPathComponent("frame_%05d.png").path
        var vf = "fps=\(fps)"
        if let scale = buildScaleFilter(resize: options.resize) {
            vf += ",\(scale)"
        } else if let maxW = options.quality.gifMaxWidth {
            vf += ",scale='min(\(maxW),iw)':-1:flags=lanczos"
        }

        onProgress(0.2, "Extracting frames…")
        let extractRes = try await ProcessRunner.run(
            executable: ffmpeg,
            arguments: ["-y", "-hide_banner", "-loglevel", "error", "-nostdin", "-protocol_whitelist", "file,crypto,data", "-i", item.url.path, "-vf", vf, framePattern]
        )
        guard extractRes.exitCode == 0 else {
            throw ConversionError.processFailed("Failed extracting frames: \(extractRes.stderr)")
        }

        let frames = (try? FileManager.default.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "png" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }) ?? []

        guard !frames.isEmpty else {
            throw ConversionError.processFailed("No video frames produced.")
        }

        onProgress(0.65, "Encoding animated WebP…")
        try await AtomicOutput.produce(at: destURL) { tempURL in
            if let img2webp {
                let delayMs = max(20, Int((1000.0 / Double(fps)).rounded()))
                var args = ["-loop", "0"]
                if options.quality == .lossless {
                    args.append(contentsOf: ["-lossless", "-d", "\(delayMs)"])
                } else {
                    args.append(contentsOf: ["-mixed", "-lossy", "-q", "\(options.quality.webpQuality)", "-d", "\(delayMs)"])
                }
                for f in frames {
                    args.append(f.path)
                }
                args.append(contentsOf: ["-o", tempURL.path])

                let res = try await ProcessRunner.run(executable: img2webp, arguments: args)
                guard res.exitCode == 0 else {
                    throw ConversionError.processFailed("img2webp failed: \(res.stderr)")
                }
            } else {
                let res = try await ProcessRunner.run(
                    executable: ffmpeg,
                    arguments: ["-y", "-hide_banner", "-loglevel", "error", "-nostdin", "-framerate", "\(fps)", "-protocol_whitelist", "file,crypto,data", "-i", framePattern, "-loop", "0", tempURL.path]
                )
                guard res.exitCode == 0 else {
                    throw ConversionError.processFailed("FFmpeg WebP mux failed: \(res.stderr)")
                }
            }
        }

        onProgress(1.0, nil)
        return [destURL]
    }

    private static func convertAnimatedWebPToVideo(
        item: DroppedItem,
        to target: FileFormat,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        let ffmpeg = try ToolLocator.require(.ffmpeg)
        guard let source = CGImageSourceCreateWithURL(item.url as CFURL, nil) else {
            throw ConversionError.invalidInput("Unable to decode animated WebP.")
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else {
            throw ConversionError.invalidInput("WebP contains no frames.")
        }

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("reform_webp2vid_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        onProgress(0.2, "Unpacking WebP frames…")
        var totalDelay = 0.0
        for i in 0..<count {
            guard let cg = CGImageSourceCreateImageAtIndex(source, i, nil) else { continue }
            let frameURL = tmpDir.appendingPathComponent(String(format: "frame_%05d.png", i))
            if let dest = CGImageDestinationCreateWithURL(frameURL as CFURL, UTType.png.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, cg, nil)
                CGImageDestinationFinalize(dest)
            }
            var delay = 0.08
            if let props = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any],
               let webpDict = props[kCGImagePropertyWebPDictionary] as? [CFString: Any],
               let d = (webpDict[kCGImagePropertyWebPUnclampedDelayTime] as? Double) ?? (webpDict[kCGImagePropertyWebPDelayTime] as? Double),
               d > 0 {
                delay = d
            }
            totalDelay += delay
        }

        let avgFPS = max(1.0, min(60.0, Double(count) / max(0.1, totalDelay)))
        let destURL = options.destinationURL(for: item.url, targetFormat: target)
        let tmpOut = AtomicOutput.temporaryURL(for: destURL)
        defer { try? FileManager.default.removeItem(at: tmpOut) }
        let pattern = tmpDir.appendingPathComponent("frame_%05d.png").path

        var args = [
            "-y", "-hide_banner", "-loglevel", "error", "-nostdin",
            "-framerate", String(format: "%.2f", avgFPS),
            "-protocol_whitelist", "file,crypto,data",
            "-i", pattern
        ]
        let outArgs = buildFFmpegOutputArgs(sourceFormat: .gif, target: target, options: options)
        // Strip audio codec flags since WebP has no audio stream
        var videoOnlyArgs: [String] = []
        var skipNext = false
        for a in outArgs {
            if skipNext { skipNext = false; continue }
            if a == "-c:a" || a == "-b:a" { skipNext = true; continue }
            videoOnlyArgs.append(a)
        }
        args.append(contentsOf: videoOnlyArgs)
        args.append(tmpOut.path)

        onProgress(0.6, "Encoding \(target.shortName)…")
        let res = try await ProcessRunner.run(executable: ffmpeg, arguments: args)
        guard res.exitCode == 0 else {
            throw ConversionError.processFailed("FFmpeg failed: \(res.stderr)")
        }

        try AtomicOutput.commit(temporaryURL: tmpOut, to: destURL)
        onProgress(1.0, nil)
        return [destURL]
    }

    // MARK: - Video -> Poster Image

    private static func extractPosterFrame(
        item: DroppedItem,
        to target: FileFormat,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        let ffmpeg = try ToolLocator.require(.ffmpeg)
        let destURL = options.destinationURL(for: item.url, targetFormat: target)
        let seekSec = min(2.0, max(0.0, (item.duration ?? 0) * 0.15))

        onProgress(0.4, "Capturing frame…")
        try await AtomicOutput.produce(at: destURL) { tempURL in
            var args = ["-y", "-hide_banner", "-loglevel", "error", "-nostdin"]
            if seekSec > 0.1 {
                args.append(contentsOf: ["-ss", String(format: "%.2f", seekSec)])
            }
            args.append(contentsOf: ["-protocol_whitelist", "file,crypto,data", "-i", item.url.path, "-frames:v", "1"])
            if let scale = buildScaleFilter(resize: options.resize) {
                args.append(contentsOf: ["-vf", scale])
            }
            args.append(tempURL.path)

            let res = try await ProcessRunner.run(executable: ffmpeg, arguments: args)
            guard res.exitCode == 0 else {
                throw ConversionError.processFailed("Frame capture failed: \(res.stderr)")
            }
        }
        onProgress(1.0, nil)
        return [destURL]
    }

    // MARK: - AFConvert Audio Fallback

    private static func runAFConvertFallback(
        afconvert: URL,
        item: DroppedItem,
        to target: FileFormat,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        let formatSpec: (fileFormat: String, dataFormat: String)?
        switch target {
        case .wav: formatSpec = ("WAVE", "LEI16")
        case .aiff: formatSpec = ("AIFF", "BEI16")
        case .m4a: formatSpec = ("m4af", options.quality == .lossless ? "alac" : "aac")
        case .aac: formatSpec = ("adts", "aac")
        case .caf: formatSpec = ("caff", "LEI16")
        case .flac: formatSpec = ("flac", "flac")
        default: formatSpec = nil
        }

        guard let spec = formatSpec else {
            throw ConversionError.missingTool(name: "ffmpeg", hint: "Install via Homebrew: brew install ffmpeg")
        }

        let destURL = options.destinationURL(for: item.url, targetFormat: target)
        onProgress(0.35, "Converting with CoreAudio…")
        try await AtomicOutput.produce(at: destURL) { tempURL in
            let res = try await ProcessRunner.run(
                executable: afconvert,
                arguments: ["-f", spec.fileFormat, "-d", spec.dataFormat, item.url.path, tempURL.path]
            )
            guard res.exitCode == 0 else {
                throw ConversionError.processFailed("afconvert failed: \(res.stderr)")
            }
        }
        onProgress(1.0, nil)
        return [destURL]
    }
}
