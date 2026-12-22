import Foundation
import Observation

@MainActor
@Observable
public final class ReformSettings {
    private let defaults = UserDefaults.standard

    public var quality: QualityPreset {
        didSet { defaults.set(quality.rawValue, forKey: "reform.quality") }
    }

    public var resize: ResizeOption {
        didSet { defaults.set(resize.rawValue, forKey: "reform.resize") }
    }

    public var outputModeRaw: String {
        didSet { defaults.set(outputModeRaw, forKey: "reform.outputMode") }
    }

    public var customOutputPath: String {
        didSet { defaults.set(customOutputPath, forKey: "reform.customOutputPath") }
    }

    public var conflictPolicy: ConflictPolicy {
        didSet { defaults.set(conflictPolicy.rawValue, forKey: "reform.conflictPolicy") }
    }

    public var preserveFolderStructure: Bool {
        didSet { defaults.set(preserveFolderStructure, forKey: "reform.preserveFolderStructure") }
    }

    public var instantConvertOnFormatClick: Bool {
        didSet { defaults.set(instantConvertOnFormatClick, forKey: "reform.instantConvert") }
    }

    public var revealInFinderAfterSingleConvert: Bool {
        didSet { defaults.set(revealInFinderAfterSingleConvert, forKey: "reform.revealAfter") }
    }

    public var outputLocation: OutputLocationMode {
        get {
            switch outputModeRaw {
            case "downloads": return .downloads
            case "desktop": return .desktop
            case "custom" where !customOutputPath.isEmpty: return .custom(customOutputPath)
            default: return .sameAsSource
            }
        }
        set {
            switch newValue {
            case .sameAsSource:
                outputModeRaw = "sameAsSource"
            case .downloads:
                outputModeRaw = "downloads"
            case .desktop:
                outputModeRaw = "desktop"
            case .custom(let path):
                customOutputPath = path
                outputModeRaw = "custom"
            }
        }
    }

    public init() {
        let qRaw = defaults.string(forKey: "reform.quality") ?? QualityPreset.balanced.rawValue
        self.quality = QualityPreset(rawValue: qRaw) ?? .balanced

        let rRaw = defaults.string(forKey: "reform.resize") ?? ResizeOption.original.rawValue
        self.resize = ResizeOption(rawValue: rRaw) ?? .original

        self.outputModeRaw = defaults.string(forKey: "reform.outputMode") ?? "sameAsSource"
        self.customOutputPath = defaults.string(forKey: "reform.customOutputPath") ?? ""

        let cRaw = defaults.string(forKey: "reform.conflictPolicy") ?? ConflictPolicy.autoRename.rawValue
        self.conflictPolicy = ConflictPolicy(rawValue: cRaw) ?? .autoRename

        if defaults.object(forKey: "reform.preserveFolderStructure") != nil {
            self.preserveFolderStructure = defaults.bool(forKey: "reform.preserveFolderStructure")
        } else {
            self.preserveFolderStructure = true
        }

        self.instantConvertOnFormatClick = defaults.bool(forKey: "reform.instantConvert")
        self.revealInFinderAfterSingleConvert = defaults.bool(forKey: "reform.revealAfter")
    }

    public func makeConversionOptions(mergeImagesIntoPDF: Bool, rootInputFolderURL: URL?) -> ConversionOptions {
        ConversionOptions(
            quality: quality,
            resize: resize,
            outputLocation: outputLocation,
            conflictPolicy: conflictPolicy,
            mergeImagesIntoPDF: mergeImagesIntoPDF,
            preserveFolderStructure: preserveFolderStructure,
            rootInputFolderURL: rootInputFolderURL
        )
    }
}
