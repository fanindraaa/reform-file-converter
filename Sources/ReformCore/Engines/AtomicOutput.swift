import Foundation

/// Helpers for writing outputs safely: tools write to a temporary sibling file and the
/// finished file is then moved/replaced into place, so a failed conversion never leaves
/// a truncated output or clobbers an existing file. Directories are never replaced.
enum AtomicOutput {
    static func temporaryURL(for destination: URL) -> URL {
        let dir = destination.deletingLastPathComponent()
        let ext = destination.pathExtension
        let name = ".reform-tmp-\(UUID().uuidString)" + (ext.isEmpty ? "" : ".\(ext)")
        return dir.appendingPathComponent(name)
    }

    static func commit(temporaryURL: URL, to destination: URL) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: destination.path, isDirectory: &isDirectory) {
            guard !isDirectory.boolValue else {
                throw ConversionError.processFailed("Destination is a folder, not a file: \(destination.lastPathComponent)")
            }
            _ = try fm.replaceItemAt(destination, withItemAt: temporaryURL)
        } else {
            try fm.moveItem(at: temporaryURL, to: destination)
        }
    }

    /// Runs `body` with a temporary output URL in the destination's folder, then commits it.
    static func produce(at destination: URL, _ body: (URL) async throws -> Void) async throws {
        let temp = temporaryURL(for: destination)
        defer { try? FileManager.default.removeItem(at: temp) }
        try await body(temp)
        try commit(temporaryURL: temp, to: destination)
    }
}
