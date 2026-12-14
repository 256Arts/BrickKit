import BrickCore
import Foundation

/// A catalog shipped inside the app (`catalog-v2.bkct.xz`, see `PublishedCatalogSource.compress`). It installs the
/// bundled file when there is no local catalog or the local one was generated earlier, so an app update brings a newer
/// catalog and a newer downloaded one is never replaced.
public struct BundledCatalogSource: BrickLink.CatalogSource {
    public let archive: URL

    public init(archive: URL) {
        self.archive = archive
    }

    /// The asset in `bundle`, or `nil` if the app doesn't include one.
    public init?(bundle: Bundle = .main) {
        guard let url = bundle.url(forResource: BrickLink.Catalog.fileName, withExtension: "xz") else { return nil }
        self.init(archive: url)
    }

    public func update(catalogAt fileURL: URL, force: Bool, session: URLSession) async throws -> BrickLink.CatalogUpdateResult {
        let partial = fileURL.deletingLastPathComponent().appending(path: ".\(fileURL.lastPathComponent).partial")
        defer { try? FileManager.default.removeItem(at: partial) }
        let bundledDate = try await Task.detached {
            try PublishedCatalogSource.decompress(from: archive, to: partial)
            return try BrickLink.Catalog(contentsOf: partial).generationDate
        }.value
        if !force, let local = try? BrickLink.Catalog(contentsOf: fileURL), local.generationDate >= bundledDate { return .notModified }
        try ConditionalDownload.replace(fileURL, with: partial)
        return .updated
    }
}
