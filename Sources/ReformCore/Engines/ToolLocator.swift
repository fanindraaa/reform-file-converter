import Foundation

public enum ExternalTool: String, CaseIterable, Sendable {
    case ffmpeg
    case ffprobe
    case cwebp
    case dwebp
    case gif2webp
    case img2webp
    case textutil
    case iconutil
    case sips
    case afconvert
    case zip
    case unzip
}

public enum ToolLocator {
    private static let searchDirectories: [String] = {
        var dirs: [String] = []
        if let res = Bundle.main.resourcePath {
            dirs.append(res)
            dirs.append((res as NSString).appendingPathComponent("bin"))
        }
        if let exec = Bundle.main.executableURL?.deletingLastPathComponent().path {
            dirs.append(exec)
        }
        dirs.append(contentsOf: [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin"
        ])
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            dirs.append(contentsOf: pathEnv.split(separator: ":").map(String.init))
        }
        var unique: [String] = []
        var seen = Set<String>()
        for dir in dirs where !dir.isEmpty && seen.insert(dir).inserted {
            if isTrustedDirectory(dir) {
                unique.append(dir)
            }
        }
        return unique
    }()

    /// Only search absolute directories that cannot be tampered with by other local users
    /// (reject world-writable locations like /tmp and directories owned by someone else).
    private static func isTrustedDirectory(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue,
              let attrs = try? fm.attributesOfItem(atPath: path),
              let permissions = (attrs[.posixPermissions] as? NSNumber)?.uint16Value,
              let owner = (attrs[.ownerAccountID] as? NSNumber)?.uint32Value else {
            return false
        }
        guard permissions & 0o002 == 0 else { return false }
        return owner == 0 || owner == getuid()
    }

    public static func url(for tool: ExternalTool) -> URL? {
        let fm = FileManager.default
        for dir in searchDirectories {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(tool.rawValue)
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    public static func require(_ tool: ExternalTool, hint: String? = nil) throws -> URL {
        if let found = url(for: tool) {
            return found
        }
        let defaultHint: String
        switch tool {
        case .ffmpeg, .ffprobe:
            defaultHint = "Install via Homebrew: brew install ffmpeg"
        case .cwebp, .dwebp, .gif2webp, .img2webp:
            defaultHint = "Install via Homebrew: brew install webp"
        default:
            defaultHint = "Ensure \(tool.rawValue) is available on this Mac."
        }
        throw ConversionError.missingTool(name: tool.rawValue, hint: hint ?? defaultHint)
    }

    public static func resourceURL(named name: String, withExtension ext: String) -> URL? {
        if let mainURL = Bundle.main.url(forResource: name, withExtension: ext) {
            return mainURL
        }
        if let resPath = Bundle.main.resourceURL {
            let bundleCandidate = resPath.appendingPathComponent("Reform_ReformCore.bundle")
            if let b = Bundle(url: bundleCandidate), let url = b.url(forResource: name, withExtension: ext) {
                return url
            }
        }
        // Safe SwiftPM fallback without calling Bundle.module directly inside .app if missing
        let moduleBundleName = "Reform_ReformCore.bundle"
        let execParent = Bundle.main.bundleURL
        let directCandidate = execParent.appendingPathComponent(moduleBundleName)
        if let b = Bundle(url: directCandidate), let url = b.url(forResource: name, withExtension: ext) {
            return url
        }
        #if SWIFT_PACKAGE
        // In `swift test`, Bundle.module resolves inside the build products directory
        if let url = Bundle.module.url(forResource: name, withExtension: ext) {
            return url
        }
        #endif
        return nil
    }
}
