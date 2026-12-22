import Foundation

public struct TargetGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let formats: [FileFormat]

    public init(title: String, formats: [FileFormat]) {
        self.id = title
        self.title = title
        self.formats = formats
    }
}

public enum ConversionRouter {
    public static func targetGroups(for item: DroppedItem) -> [TargetGroup] {
        let src = item.detectedFormat

        switch src {
        case .lottie:
            return [
                TargetGroup(title: "Animation & Video", formats: [.gif, .webp, .mp4, .mov, .webm]),
                TargetGroup(title: "Image & Source", formats: [.png, .json])
            ]

        case .lottieJson:
            return [
                TargetGroup(title: "Animation & Video", formats: [.gif, .webp, .mp4, .mov, .webm]),
                TargetGroup(title: "Image & Package", formats: [.png, .lottie]),
                TargetGroup(title: "Data", formats: [.yaml, .plist, .xml, .txt, .pdf])
            ]

        case .gif:
            let animTargets: [FileFormat] = item.isAnimated
                ? [.webp, .mp4, .mov, .webm, .mkv]
                : [.webp, .png, .jpg, .avif]
            let imgTargets: [FileFormat] = item.isAnimated
                ? [.png, .jpg, .avif, .heic, .tiff, .pdf]
                : [.heic, .tiff, .bmp, .ico, .pdf]
            return [
                TargetGroup(title: item.isAnimated ? "Animation & Video" : "Popular", formats: animTargets),
                TargetGroup(title: "Image", formats: imgTargets)
            ]

        case .webp where item.isAnimated:
            return [
                TargetGroup(title: "Animation & Video", formats: [.gif, .mp4, .mov, .webm]),
                TargetGroup(title: "Image", formats: [.png, .jpg, .avif, .heic, .tiff, .pdf])
            ]

        case .svg:
            return [
                TargetGroup(title: "Popular", formats: [.png, .webp, .jpg, .avif, .pdf]),
                TargetGroup(title: "More", formats: [.heic, .tiff, .bmp, .ico, .icns])
            ]

        case .pdf:
            return [
                TargetGroup(title: "Render as Image", formats: [.png, .jpg, .webp, .avif, .heic, .tiff]),
                TargetGroup(title: "Extract Document", formats: [.docx, .txt, .md, .html, .rtf])
            ]

        default:
            break
        }

        switch src.category {
        case .image:
            let popular: [FileFormat] = [.png, .jpg, .webp, .avif, .heic, .gif, .pdf].filter { $0 != src }
            let more: [FileFormat] = [.tiff, .bmp, .ico, .icns, .jp2].filter { $0 != src }
            return [
                TargetGroup(title: "Popular", formats: popular),
                TargetGroup(title: "More Formats", formats: more)
            ]

        case .video:
            let videoTargets: [FileFormat] = [.mp4, .mov, .webm, .gif, .webp, .mkv, .avi].filter { $0 != src }
            let audioTargets: [FileFormat] = [.mp3, .wav, .m4a, .flac, .aac, .ogg, .opus, .aiff]
            let frameTargets: [FileFormat] = [.png, .jpg]
            return [
                TargetGroup(title: "Video & Animation", formats: videoTargets),
                TargetGroup(title: "Extract Audio", formats: audioTargets),
                TargetGroup(title: "Poster Frame", formats: frameTargets)
            ]

        case .audio:
            let audioTargets: [FileFormat] = [.mp3, .wav, .m4a, .flac, .aac, .ogg, .opus, .aiff, .caf].filter { $0 != src }
            return [
                TargetGroup(title: "Audio Formats", formats: audioTargets)
            ]

        case .document:
            let primary: [FileFormat] = [.pdf, .docx, .md, .html, .txt, .rtf].filter { $0 != src }
            let extra: [FileFormat] = [.doc, .odt].filter { $0 != src }
            return [
                TargetGroup(title: "Document Formats", formats: primary),
                TargetGroup(title: "More Formats", formats: extra)
            ]

        case .data:
            let dataTargets: [FileFormat] = [.json, .yaml, .csv, .tsv, .xml, .plist, .toml].filter { $0 != src }
            let docTargets: [FileFormat] = [.md, .html, .txt, .pdf]
            return [
                TargetGroup(title: "Data Formats", formats: dataTargets),
                TargetGroup(title: "Export Document", formats: docTargets)
            ]

        case .animation:
            return []
        }
    }

    public static func allTargets(for item: DroppedItem) -> [FileFormat] {
        targetGroups(for: item).flatMap(\.formats)
    }

    /// Returns formats that ALL given items can convert into (preserving sensible ranking from the first item).
    public static func commonTargetGroups(for items: [DroppedItem]) -> [TargetGroup] {
        guard let first = items.first else { return [] }
        if items.count == 1 {
            return targetGroups(for: first)
        }
        let sets = items.map { Set(allTargets(for: $0)) }
        let intersection = sets.dropFirst().reduce(sets[0]) { $0.intersection($1) }
        guard !intersection.isEmpty else { return [] }

        return targetGroups(for: first).compactMap { group in
            let filtered = group.formats.filter { intersection.contains($0) }
            return filtered.isEmpty ? nil : TargetGroup(title: group.title, formats: filtered)
        }
    }

    public static func recommendedDefaultTarget(for item: DroppedItem) -> FileFormat? {
        switch item.detectedFormat {
        case .png: return .webp
        case .jpg, .heic, .tiff, .bmp, .rawImage: return .png
        case .webp: return item.isAnimated ? .gif : .png
        case .avif: return .png
        case .gif: return item.isAnimated ? .mp4 : .png
        case .svg: return .png
        case .mov, .webm, .mkv, .avi, .ogv, .flv, .wmv, .mpeg: return .mp4
        case .mp4: return .gif
        case .wav, .flac, .aiff, .caf, .wma: return .mp3
        case .mp3, .m4a, .aac, .ogg, .opus: return .wav
        case .lottie: return .gif
        case .lottieJson: return .gif
        case .docx, .doc, .odt, .rtf, .md, .html, .txt: return .pdf
        case .pdf: return .png
        case .json: return .yaml
        case .yaml, .csv, .tsv, .xml, .plist, .toml: return .json
        default:
            return allTargets(for: item).first
        }
    }

    public static func canConvert(item: DroppedItem, to target: FileFormat) -> Bool {
        allTargets(for: item).contains(target)
    }

    public static func execute(
        job: ConversionJob,
        options: ConversionOptions,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws -> [URL] {
        // Multi-image merge into a single PDF
        if job.sourceItems.count > 1 && job.targetFormat == .pdf && options.mergeImagesIntoPDF {
            return try await ImageConverter.mergeToPDF(items: job.sourceItems, options: options, onProgress: onProgress)
        }

        let item = job.primaryItem
        let src = item.detectedFormat
        let dst = job.targetFormat

        guard canConvert(item: item, to: dst) else {
            throw ConversionError.unsupportedConversion(from: src, to: dst)
        }

        if src == .lottie || src == .lottieJson {
            return try await LottieConverter.convert(item: item, to: dst, options: options, onProgress: onProgress)
        }

        if src.category == .data {
            return try await DataConverter.convert(item: item, to: dst, options: options, onProgress: onProgress)
        }

        if src.category == .document {
            return try await DocumentConverter.convert(item: item, to: dst, options: options, onProgress: onProgress)
        }

        // Video or Audio or animated GIF/WebP -> video/audio
        if src.category == .video || src.category == .audio {
            return try await MediaConverter.convert(item: item, to: dst, options: options, onProgress: onProgress)
        }

        if (src == .gif || src == .webp) && (dst.category == .video || dst.category == .audio) {
            return try await MediaConverter.convert(item: item, to: dst, options: options, onProgress: onProgress)
        }

        if src.category == .image {
            return try await ImageConverter.convert(item: item, to: dst, options: options, onProgress: onProgress)
        }

        throw ConversionError.unsupportedConversion(from: src, to: dst)
    }
}
