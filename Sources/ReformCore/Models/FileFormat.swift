import Foundation
import UniformTypeIdentifiers

public enum FormatCategory: String, CaseIterable, Codable, Sendable {
    case image = "Image"
    case video = "Video"
    case audio = "Audio"
    case animation = "Animation"
    case document = "Document"
    case data = "Data"

    public var systemImage: String {
        switch self {
        case .image: return "photo"
        case .video: return "film"
        case .audio: return "waveform"
        case .animation: return "sparkles"
        case .document: return "doc.richtext"
        case .data: return "curlybraces"
        }
    }
}

public enum FileFormat: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    // Images
    case png
    case jpg
    case webp
    case avif
    case heic
    case gif
    case tiff
    case bmp
    case ico
    case icns
    case svg
    case psd
    case tga
    case exr
    case jp2
    case jxl
    case rawImage

    // Video
    case mp4
    case mov
    case webm
    case mkv
    case avi
    case ogv
    case flv
    case wmv
    case mpeg

    // Audio
    case mp3
    case wav
    case m4a
    case aac
    case flac
    case ogg
    case opus
    case aiff
    case caf
    case wma

    // Lottie / Animation
    case lottie
    case lottieJson

    // Documents
    case pdf
    case docx
    case doc
    case odt
    case rtf
    case md
    case html
    case txt

    // Structured Data
    case json
    case yaml
    case csv
    case tsv
    case xml
    case plist
    case toml

    public var id: String { rawValue }

    public var category: FormatCategory {
        switch self {
        case .png, .jpg, .webp, .avif, .heic, .gif, .tiff, .bmp, .ico, .icns, .svg, .psd, .tga, .exr, .jp2, .jxl, .rawImage:
            return .image
        case .mp4, .mov, .webm, .mkv, .avi, .ogv, .flv, .wmv, .mpeg:
            return .video
        case .mp3, .wav, .m4a, .aac, .flac, .ogg, .opus, .aiff, .caf, .wma:
            return .audio
        case .lottie, .lottieJson:
            return .animation
        case .pdf, .docx, .doc, .odt, .rtf, .md, .html, .txt:
            return .document
        case .json, .yaml, .csv, .tsv, .xml, .plist, .toml:
            return .data
        }
    }

    /// Primary file extension used when writing outputs in this format.
    public var fileExtension: String {
        switch self {
        case .lottieJson: return "json"
        case .rawImage: return "dng"
        default: return rawValue
        }
    }

    /// All file extensions recognized as this format on input.
    public var inputExtensions: [String] {
        switch self {
        case .jpg: return ["jpg", "jpeg", "jfif", "jpe"]
        case .avif: return ["avif", "avis"]
        case .heic: return ["heic", "heif"]
        case .tiff: return ["tiff", "tif"]
        case .rawImage: return ["dng", "cr2", "cr3", "nef", "arw", "raf", "rw2", "orf", "sr2", "pef"]
        case .mp4: return ["mp4", "m4v"]
        case .mpeg: return ["mpg", "mpeg", "ts", "mts", "m2ts", "vob", "3gp", "3gpp"]
        case .m4a: return ["m4a", "m4b", "m4r"]
        case .ogg: return ["ogg", "oga"]
        case .aiff: return ["aiff", "aif", "aifc"]
        case .lottieJson: return []
        case .rtf: return ["rtf", "rtfd"]
        case .md: return ["md", "markdown"]
        case .html: return ["html", "htm"]
        case .txt: return ["txt", "text", "log"]
        case .yaml: return ["yaml", "yml"]
        default: return [rawValue]
        }
    }

    public var shortName: String {
        switch self {
        case .jpg: return "JPG"
        case .tiff: return "TIFF"
        case .jp2: return "JP2"
        case .jxl: return "JXL"
        case .rawImage: return "RAW"
        case .lottie: return "Lottie"
        case .lottieJson: return "Lottie JSON"
        case .docx: return "Word (DOCX)"
        case .doc: return "Word (DOC)"
        case .md: return "Markdown"
        case .plist: return "Plist"
        case .webp: return "WebP"
        case .webm: return "WebM"
        default: return rawValue.uppercased()
        }
    }

    public var compactLabel: String {
        switch self {
        case .lottie: return ".lottie"
        case .lottieJson: return "JSON"
        case .docx: return "DOCX"
        case .doc: return "DOC"
        case .md: return "MD"
        case .webp: return "WebP"
        case .webm: return "WebM"
        case .plist: return "PLIST"
        default: return rawValue.uppercased()
        }
    }

    public var subtitle: String {
        switch self {
        case .png: return "Lossless raster image"
        case .jpg: return "Compressed photo"
        case .webp: return "Modern web image"
        case .avif: return "Next-gen compact image"
        case .heic: return "Apple high-efficiency"
        case .gif: return "Animated / raster GIF"
        case .tiff: return "Print & archive image"
        case .bmp: return "Windows bitmap"
        case .ico: return "Windows icon"
        case .icns: return "macOS app icon"
        case .svg: return "Scalable vector"
        case .mp4: return "H.264 universal video"
        case .mov: return "QuickTime video"
        case .webm: return "VP9 web video"
        case .mkv: return "Matroska video"
        case .avi: return "Legacy AVI video"
        case .mp3: return "Universal lossy audio"
        case .wav: return "Uncompressed PCM"
        case .m4a: return "Apple AAC audio"
        case .aac: return "Raw AAC stream"
        case .flac: return "Lossless audio"
        case .ogg: return "Ogg Opus audio"
        case .opus: return "Opus audio"
        case .aiff: return "Apple uncompressed"
        case .caf: return "Core Audio format"
        case .lottie: return "dotLottie package"
        case .lottieJson: return "Lottie animation JSON"
        case .pdf: return "Portable document"
        case .docx: return "Microsoft Word"
        case .doc: return "Legacy Word doc"
        case .odt: return "OpenDocument text"
        case .rtf: return "Rich text format"
        case .md: return "Markdown text"
        case .html: return "Web document"
        case .txt: return "Plain text"
        case .json: return "JSON data"
        case .yaml: return "YAML config"
        case .csv: return "Comma-separated"
        case .tsv: return "Tab-separated"
        case .xml: return "XML document"
        case .plist: return "Apple property list"
        case .toml: return "TOML config"
        default: return shortName
        }
    }

    public var imageIOTypeIdentifier: String? {
        switch self {
        case .png: return UTType.png.identifier
        case .jpg: return UTType.jpeg.identifier
        case .avif: return "public.avif"
        case .heic: return UTType.heic.identifier
        case .gif: return UTType.gif.identifier
        case .tiff: return UTType.tiff.identifier
        case .bmp: return UTType.bmp.identifier
        case .ico: return UTType.ico.identifier
        case .icns: return UTType.icns.identifier
        case .jp2: return "public.jpeg-2000"
        case .tga: return "com.truevision.tga-image"
        case .exr: return "com.ilm.openexr-image"
        case .pdf: return UTType.pdf.identifier
        default: return nil
        }
    }

    public static func from(extension ext: String) -> FileFormat? {
        let normalized = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !normalized.isEmpty else { return nil }
        for format in FileFormat.allCases {
            if format.inputExtensions.contains(normalized) {
                return format
            }
        }
        return nil
    }
}
