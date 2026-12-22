import Foundation

public struct FolderScanResult: Sendable {
    public let items: [DroppedItem]
    public let skippedCount: Int
    public let rootFolderURL: URL?

    public init(items: [DroppedItem], skippedCount: Int, rootFolderURL: URL?) {
        self.items = items
        self.skippedCount = skippedCount
        self.rootFolderURL = rootFolderURL
    }
}

public enum FolderScanner {
    private static let ignoredDirectories: Set<String> = [
        ".git", ".svn", ".hg", "node_modules", ".Trash", "__MACOSX", ".build", ".DS_Store"
    ]

    public static func scan(urls: [URL]) async -> FolderScanResult {
        var fileURLs: [URL] = []
        var rootFolder: URL?
        let fm = FileManager.default

        if urls.count == 1 {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: urls[0].path, isDirectory: &isDir), isDir.boolValue,
               urls[0].pathExtension.lowercased() != "rtfd" {
                rootFolder = urls[0]
            }
        }

        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue && url.pathExtension.lowercased() != "rtfd" {
                collectFiles(in: url, into: &fileURLs)
            } else {
                fileURLs.append(url)
            }
        }

        // Deduplicate preserving order
        var seen = Set<String>()
        let uniqueURLs = fileURLs.filter { seen.insert($0.standardizedFileURL.path).inserted }

        var items: [DroppedItem] = []
        var skipped = 0

        for fileURL in uniqueURLs {
            if let item = await FormatDetector.inspect(url: fileURL) {
                items.append(item)
            } else {
                skipped += 1
            }
        }

        return FolderScanResult(items: items, skippedCount: skipped, rootFolderURL: rootFolder)
    }

    private static func collectFiles(in directory: URL, into results: inout [URL]) {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        while let next = enumerator.nextObject() as? URL {
            let name = next.lastPathComponent
            if ignoredDirectories.contains(name) {
                enumerator.skipDescendants()
                continue
            }
            let values = try? next.resourceValues(forKeys: [.isDirectoryKey])
            if values?.isDirectory == true {
                if next.pathExtension.lowercased() == "rtfd" {
                    results.append(next)
                    enumerator.skipDescendants()
                }
                continue
            }
            results.append(next)
        }
    }
}
