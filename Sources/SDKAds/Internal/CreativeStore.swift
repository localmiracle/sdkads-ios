import Foundation
import UIKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// A cached creative file the ad page can be served from.
struct CachedFile {
    let url: URL
    let mimeType: String
    let size: Int64
}

/// The creative files on disk (ТЗ 10.2): Caches/online.sdkads/creatives, one file per creative
/// named by the SHA-256 of its creative_url string; its sniffed MIME type and its download time
/// are extended attributes (the modification time is the last use). Least recently used files go
/// past `CreativeCachePolicy.maxTotalBytes`; a file older than `CreativeCachePolicy.maxAge` is a miss. Every call runs on a private serial queue,
/// never on the main thread; every error is logged and makes the creative load from the network.
final class CreativeStore {
    static let shared = CreativeStore()

    private static let mimeAttribute = "online.sdkads.mime"
    private static let downloadedAttribute = "online.sdkads.downloaded"

    private let queue = DispatchQueue(label: "online.sdkads.creatives", qos: .utility)
    private let fileManager = FileManager()
    /// Sizes and last use of the files, read from the directory when first needed.
    private var index: [String: CachedCreative]?

    private init() {
        // The store lives as long as the app, so the observer is never removed.
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { [weak self] _ in
            self?.trimMemory()
        }
    }

    private lazy var directory: URL? = {
        guard let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return caches.appendingPathComponent("online.sdkads", isDirectory: true).appendingPathComponent("creatives", isDirectory: true)
    }()

    /// Where a download is written before it is moved into the cache.
    func temporaryFile() -> URL {
        fileManager.temporaryDirectory.appendingPathComponent("online.sdkads-\(UUID().uuidString).part")
    }

    /// True if the creative of `creativeUrl` (the exact string of the preload answer) is cached
    /// and fresh; it then counts as just used.
    func contains(_ creativeUrl: String, completion: @escaping (Bool) -> Void) {
        let name = CreativeCachePolicy.fileName(for: creativeUrl)
        queue.async {
            completion(self.lookUp(name) != nil)
        }
    }

    /// The cached file named `name` for the ad page, nil when it is not cached.
    func file(named name: String, completion: @escaping (CachedFile?) -> Void) {
        queue.async {
            completion(CreativeCachePolicy.isFileName(name) ? self.lookUp(name) : nil)
        }
    }

    /// Moves a finished download into the cache, after making room for it.
    func store(_ temporary: URL, for creativeUrl: String, mimeType: String, size: Int64) {
        let name = CreativeCachePolicy.fileName(for: creativeUrl)
        queue.async {
            defer { try? self.fileManager.removeItem(at: temporary) }
            guard size <= CreativeCachePolicy.maxFileBytes, let directory = self.directory else { return }
            do {
                try self.fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                var entries = self.loadIndex()
                for evicted in CreativeCachePolicy.evictions(entries: Array(entries.values), incomingBytes: size, replacing: name) {
                    try? self.fileManager.removeItem(at: directory.appendingPathComponent(evicted))
                    entries[evicted] = nil
                }
                try Self.setAttribute(Self.mimeAttribute, mimeType, of: temporary)
                try Self.setAttribute(Self.downloadedAttribute, String(Date().timeIntervalSince1970), of: temporary)
                let target = directory.appendingPathComponent(name)
                // rename(2) replaces the old copy at once: a reader sees the old file or the new one.
                guard rename(temporary.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
                entries[name] = CachedCreative(name: name, bytes: size, lastUsed: Date())
                self.index = entries
            } catch {
                Log.sdk.info("creative not cached (\(String(describing: error), privacy: .public))")
            }
        }
    }

    /// Memory warning: the file list is read from disk again when next needed; the files stay.
    private func trimMemory() {
        queue.async { self.index = nil }
    }

    private func lookUp(_ name: String) -> CachedFile? {
        guard let directory else { return nil }
        var entries = loadIndex()
        guard let entry = entries[name] else { return nil }
        let file = directory.appendingPathComponent(name)
        let downloadedAt = Self.attribute(Self.downloadedAttribute, of: file).flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
        guard let mimeType = Self.attribute(Self.mimeAttribute, of: file).flatMap(CreativeCachePolicy.acceptedMimeType),
              !CreativeCachePolicy.isExpired(downloadedAt: downloadedAt, now: Date()) else {
            try? fileManager.removeItem(at: file)
            entries[name] = nil
            index = entries
            return nil
        }
        let now = Date()
        try? fileManager.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        entries[name] = CachedCreative(name: name, bytes: entry.bytes, lastUsed: now)
        index = entries
        return CachedFile(url: file, mimeType: mimeType, size: entry.bytes)
    }

    private func loadIndex() -> [String: CachedCreative] {
        if let index { return index }
        var entries: [String: CachedCreative] = [:]
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        if let directory, let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) {
            for file in files {
                let name = file.lastPathComponent
                guard CreativeCachePolicy.isFileName(name), let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                entries[name] = CachedCreative(name: name, bytes: Int64(values.fileSize ?? 0), lastUsed: values.contentModificationDate ?? .distantPast)
            }
        }
        index = entries
        return entries
    }

    private static func setAttribute(_ name: String, _ value: String, of file: URL) throws {
        let bytes = Array(value.utf8)
        guard setxattr(file.path, name, bytes, bytes.count, 0, 0) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func attribute(_ name: String, of file: URL) -> String? {
        var buffer = [UInt8](repeating: 0, count: 128)
        let length = getxattr(file.path, name, &buffer, buffer.count, 0, 0)
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(length), as: UTF8.self)
    }
}
