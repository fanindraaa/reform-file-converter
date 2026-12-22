import Foundation

public enum QualityPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case compact
    case balanced
    case high
    case lossless

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .compact: return "Compact"
        case .balanced: return "Balanced"
        case .high: return "High"
        case .lossless: return "Lossless"
        }
    }

    public var imageCompressionQuality: Double {
        switch self {
        case .compact: return 0.62
        case .balanced: return 0.85
        case .high: return 0.94
        case .lossless: return 1.0
        }
    }

    public var webpQuality: Int {
        switch self {
        case .compact: return 65
        case .balanced: return 85
        case .high: return 94
        case .lossless: return 100
        }
    }

    public var h264CRF: Int {
        switch self {
        case .compact: return 26
        case .balanced: return 21
        case .high: return 17
        case .lossless: return 12
        }
    }

    public var vp9CRF: Int {
        switch self {
        case .compact: return 34
        case .balanced: return 28
        case .high: return 22
        case .lossless: return 15
        }
    }

    public var audioBitrateKbps: Int {
        switch self {
        case .compact: return 128
        case .balanced: return 192
        case .high: return 320
        case .lossless: return 320
        }
    }

    public var gifMaxWidth: Int? {
        switch self {
        case .compact: return 480
        case .balanced: return 720
        case .high: return 1080
        case .lossless: return nil
        }
    }

    public var gifFPS: Int {
        switch self {
        case .compact: return 12
        case .balanced: return 15
        case .high: return 24
        case .lossless: return 30
        }
    }
}

public enum ResizeOption: String, CaseIterable, Codable, Identifiable, Sendable {
    case original
    case max1920
    case max1280
    case max800
    case half

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .original: return "Original Size"
        case .max1920: return "Max 1920px"
        case .max1280: return "Max 1280px"
        case .max800: return "Max 800px"
        case .half: return "50% Scale"
        }
    }

    public func targetPixelSize(for width: Int, height: Int) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (width, height) }
        switch self {
        case .original:
            return (width, height)
        case .half:
            return (max(1, width / 2), max(1, height / 2))
        case .max1920:
            return fitted(width: width, height: height, maxDimension: 1920)
        case .max1280:
            return fitted(width: width, height: height, maxDimension: 1280)
        case .max800:
            return fitted(width: width, height: height, maxDimension: 800)
        }
    }

    private func fitted(width: Int, height: Int, maxDimension: Int) -> (Int, Int) {
        let longest = max(width, height)
        guard longest > maxDimension else { return (width, height) }
        let ratio = Double(maxDimension) / Double(longest)
        return (
            max(1, Int((Double(width) * ratio).rounded())),
            max(1, Int((Double(height) * ratio).rounded()))
        )
    }
}

public enum OutputLocationMode: Codable, Hashable, Sendable {
    case sameAsSource
    case downloads
    case desktop
    case custom(String)

    public var displayName: String {
        switch self {
        case .sameAsSource: return "Same as source"
        case .downloads: return "Downloads"
        case .desktop: return "Desktop"
        case .custom(let path):
            return URL(fileURLWithPath: path).lastPathComponent
        }
    }

    public func resolveDirectory(for sourceURL: URL) -> URL {
        switch self {
        case .sameAsSource:
            return sourceURL.deletingLastPathComponent()
        case .downloads:
            return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? sourceURL.deletingLastPathComponent()
        case .desktop:
            return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? sourceURL.deletingLastPathComponent()
        case .custom(let path):
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }
}

public enum ConflictPolicy: String, CaseIterable, Codable, Identifiable, Sendable {
    case autoRename
    case overwrite

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .autoRename: return "Keep both (auto-rename)"
        case .overwrite: return "Replace existing"
        }
    }
}

public struct ConversionOptions: Codable, Hashable, Sendable {
    public var quality: QualityPreset
    public var resize: ResizeOption
    public var outputLocation: OutputLocationMode
    public var conflictPolicy: ConflictPolicy
    public var mergeImagesIntoPDF: Bool
    public var preserveFolderStructure: Bool
    public var rootInputFolderURL: URL?

    public init(
        quality: QualityPreset = .balanced,
        resize: ResizeOption = .original,
        outputLocation: OutputLocationMode = .sameAsSource,
        conflictPolicy: ConflictPolicy = .autoRename,
        mergeImagesIntoPDF: Bool = false,
        preserveFolderStructure: Bool = true,
        rootInputFolderURL: URL? = nil
    ) {
        self.quality = quality
        self.resize = resize
        self.outputLocation = outputLocation
        self.conflictPolicy = conflictPolicy
        self.mergeImagesIntoPDF = mergeImagesIntoPDF
        self.preserveFolderStructure = preserveFolderStructure
        self.rootInputFolderURL = rootInputFolderURL
    }

    /// Resolves a conflict-safe destination URL for a single output file.
    public func destinationURL(for sourceURL: URL, targetFormat: FileFormat, suffix: String? = nil) -> URL {
        let baseDir: URL
        if case .sameAsSource = outputLocation {
            baseDir = sourceURL.deletingLastPathComponent()
        } else if preserveFolderStructure, let rootFolder = rootInputFolderURL {
            let rootPath = rootFolder.standardizedFileURL.path
            let sourceDirPath = sourceURL.deletingLastPathComponent().standardizedFileURL.path
            let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
            if sourceDirPath == rootPath || sourceDirPath.hasPrefix(rootPrefix) {
                let rel = String(sourceDirPath.dropFirst(rootPath.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let targetRoot = outputLocation.resolveDirectory(for: sourceURL).appendingPathComponent(rootFolder.lastPathComponent, isDirectory: true)
                baseDir = rel.isEmpty ? targetRoot : targetRoot.appendingPathComponent(rel, isDirectory: true)
            } else {
                baseDir = outputLocation.resolveDirectory(for: sourceURL)
            }
        } else {
            baseDir = outputLocation.resolveDirectory(for: sourceURL)
        }

        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)

        let stem = sourceURL.deletingPathExtension().lastPathComponent + (suffix ?? "")
        let ext = targetFormat.fileExtension
        let candidate = baseDir.appendingPathComponent("\(stem).\(ext)")

        let fm = FileManager.default
        var candidateIsDirectory: ObjCBool = false
        let candidateExists = fm.fileExists(atPath: candidate.path, isDirectory: &candidateIsDirectory)
        let candidateIsDir = candidateExists && candidateIsDirectory.boolValue
        let candidateIsSource = candidate.standardizedFileURL == sourceURL.standardizedFileURL

        if conflictPolicy == .overwrite && !candidateIsDir && !candidateIsSource {
            return candidate
        }

        if !candidateExists && !candidateIsSource {
            return candidate
        }

        var index = 1
        while true {
            let numbered = baseDir.appendingPathComponent("\(stem) (\(index)).\(ext)")
            if !fm.fileExists(atPath: numbered.path) && numbered.standardizedFileURL != sourceURL.standardizedFileURL {
                return numbered
            }
            index += 1
        }
    }
}
