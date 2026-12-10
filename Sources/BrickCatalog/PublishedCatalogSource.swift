import BrickCore
import Compression
import Foundation

/// Our own published catalog: a BKCT file (`BrickLink.Catalog`) compressed as xz (`catalog-v2.bkct.xz`), served from
/// a stable URL such as a GitHub release asset. xz carries its own checksum, so a damaged download fails to unpack.
public struct PublishedCatalogSource: BrickLink.CatalogSource {
    /// The asset name for the current catalog version.
    public static let assetName = "\(BrickLink.Catalog.fileName).xz"

    public let remote: URL

    /// - Parameter baseURL: Where the asset is published, e.g. `https://github.com/<owner>/<repo>/releases/latest/download`.
    public init(baseURL: URL) {
        self.remote = baseURL.appending(path: Self.assetName)
    }

    public init(remote: URL) {
        self.remote = remote
    }

    public func update(catalogAt fileURL: URL, force: Bool, session: URLSession) async throws -> BrickLink.CatalogUpdateResult {
        try await ConditionalDownload(remote: remote, fileURL: fileURL).run(force: force, session: session) { download in
            let partial = fileURL.deletingLastPathComponent().appending(path: ".\(fileURL.lastPathComponent).partial")
            defer { try? FileManager.default.removeItem(at: partial) }
            try Self.decompress(from: download, to: partial)
            try ConditionalDownload.replace(fileURL, with: partial)
        }
    }

    /// Compresses a catalog file for publishing (the asset `PublishedCatalogSource` downloads).
    public static func compress(_ catalog: URL, to destination: URL) throws {
        try transform(.compress, from: catalog, to: destination)
    }

    static func decompress(from source: URL, to destination: URL) throws {
        do {
            try transform(.decompress, from: source, to: destination)
        } catch let error as FilterError {
            throw BrickLink.CatalogError.download("decompression failed (\(error))")
        }
    }

    private static func transform(_ operation: FilterOperation, from source: URL, to destination: URL) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        FileManager.default.createFile(atPath: destination.path(percentEncoded: false), contents: nil)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        let filter = try OutputFilter(operation, using: .lzma, bufferCapacity: 1 << 20) { chunk in
            if let chunk { try output.write(contentsOf: chunk) }
        }
        while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty {
            try filter.write(chunk)
        }
        try filter.finalize()
    }
}
