import CryptoKit
import Foundation

/// A cache directory with one file per entry, named by a hash of the entry's key.
///
/// The file holds the value as is (a PNG, a JSON document), so the cache can be inspected with any tool. Its
/// modification date is when the value was fetched; an empty file remembers that the source has no value for
/// the key. Reads stamp the access date, which `trim(toBytes:)` evicts by.
final class DiskStore: Sendable {
    let directory: URL
    let fileExtension: String

    /// Every file counts at least this much towards the size, so remembered misses get trimmed too.
    static let minimumFileCost = 512

    init(directory: URL, fileExtension: String) {
        self.directory = directory
        self.fileExtension = fileExtension
    }

    struct Record: Sendable {
        /// `nil`: the source had nothing for this key.
        var data: Data?
        var date: Date
    }

    /// `ab/abcdef….ext`: the first byte of the hash names a subdirectory, keeping directories small.
    func fileURL(for name: String) -> URL {
        let hex = SHA256.hash(data: Data(name.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: String(hex.prefix(2)), directoryHint: .isDirectory)
            .appending(path: hex, directoryHint: .notDirectory).appendingPathExtension(fileExtension)
    }

    func read(_ name: String, now: Date = .now) -> Record? {
        var url = fileURL(for: name)
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else { return nil }
        var values = URLResourceValues()
        values.contentAccessDate = now
        try? url.setResourceValues(values)
        return Record(data: data.isEmpty ? nil : data, date: date)
    }

    func write(_ record: Record, for name: String) {
        var url = fileURL(for: name)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (record.data ?? Data()).write(to: url, options: .atomic)
            var values = URLResourceValues()
            values.contentModificationDate = record.date
            values.contentAccessDate = record.date
            try url.setResourceValues(values)
        } catch {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func remove(_ name: String) {
        try? FileManager.default.removeItem(at: fileURL(for: name))
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    private static let fileKeys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .contentAccessDateKey]

    private func files() -> [(url: URL, cost: Int, used: Date)] {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Self.fileKeys) else { return [] }
        var result: [(url: URL, cost: Int, used: Date)] = []
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(Self.fileKeys)), values.isRegularFile == true else { continue }
            result.append((url, max(values.totalFileAllocatedSize ?? 0, Self.minimumFileCost), values.contentAccessDate ?? .distantPast))
        }
        return result
    }

    /// Bytes on disk.
    var size: Int { files().reduce(0) { $0 + $1.cost } }

    /// Deletes the least recently used files until the rest take at most `bytes`.
    func trim(toBytes bytes: Int) {
        let files = files()
        var total = files.reduce(0) { $0 + $1.cost }
        guard total > bytes else { return }
        for file in files.sorted(by: { $0.used < $1.used }) {
            guard total > bytes else { break }
            try? FileManager.default.removeItem(at: file.url)
            total -= file.cost
        }
    }
}
