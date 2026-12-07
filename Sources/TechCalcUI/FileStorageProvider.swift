import Foundation
import TechCalcCore

/// The file-backed `StorageProvider`.
///
/// It lives here, not in TechCalcCore, because the core does no file I/O: this is the shell side
/// of the injection seam. Writes are atomic so a crash mid-save cannot truncate `state.json`.
public final class FileStorageProvider: StorageProvider, @unchecked Sendable {
    private let lock = NSLock()
    private let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// `~/Library/Application Support/TechCalc/state.json`.
    public static func applicationSupport(bundleFolder: String = "TechCalc") throws -> FileStorageProvider {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let folder = base.appendingPathComponent(bundleFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return FileStorageProvider(url: folder.appendingPathComponent("state.json"))
    }

    public func loadDocumentData() throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    public func saveDocumentData(_ data: Data) throws {
        lock.lock()
        defer { lock.unlock() }
        try data.write(to: url, options: .atomic)
    }

    /// Moves the document to `state.json.bad`, or to the first free `state.json.bad2`, `bad3`, …
    /// so an earlier backup is never replaced.
    public func setAsideUnreadableDocument() throws {
        lock.lock()
        defer { lock.unlock() }
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var backup = url.appendingPathExtension("bad")
        var number = 2
        while FileManager.default.fileExists(atPath: backup.path) {
            backup = url.appendingPathExtension("bad\(number)")
            number += 1
        }
        try FileManager.default.moveItem(at: url, to: backup)
    }
}
