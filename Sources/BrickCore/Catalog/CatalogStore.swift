import Foundation
import Observation

extension BrickLink {
    public enum CatalogUpdateResult: Sendable, Equatable {
        case updated
        case notModified
    }

    /// Where a catalog comes from: our published catalog (`BrickCatalog`) or another publisher.
    public protocol CatalogSource: Sendable {
        /// Installs a newer catalog at `fileURL`: validated (it must open as a `Catalog`) and swapped in
        /// atomically, leaving the old file untouched on failure. `force` (or a missing file) skips any
        /// "not modified" check.
        func update(catalogAt fileURL: URL, force: Bool, session: URLSession) async throws -> CatalogUpdateResult
    }
}

/// Owns the on-disk catalog: loads it, checks its source for updates at launch and on demand, and keeps
/// the previous catalog whenever an update fails.
@MainActor @Observable
public final class CatalogStore {
    public enum State: Sendable, Equatable {
        /// Opening the local file, or downloading it for the first time.
        case loading
        case ready
        /// A newer catalog is downloading; `catalog` still serves the old one.
        case updating
        /// Nothing usable (`catalog == nil`), or the last update failed (old `catalog` kept).
        case error(String)
    }

    public private(set) var state: State = .loading
    public private(set) var catalog: BrickLink.Catalog?
    /// When the catalog file on disk was last replaced by a download.
    public private(set) var lastUpdated: Date?
    /// When we last successfully asked the source (including "not modified").
    public private(set) var lastChecked: Date?

    public let fileURL: URL
    @ObservationIgnored public let source: any BrickLink.CatalogSource
    /// Items fetched from BrickLink on this device; attached to every catalog this store loads.
    @ObservationIgnored public let supplement: CatalogSupplement?
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var started = false

    /// Default location: `Application Support/BrickKit`.
    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "BrickKit", directoryHint: .isDirectory)
    }

    public init(source: any BrickLink.CatalogSource, directory: URL = CatalogStore.defaultDirectory,
                session: URLSession = .shared, supplement: CatalogSupplement? = nil) {
        self.fileURL = directory.appending(path: BrickLink.Catalog.fileName)
        self.source = source
        self.supplement = supplement
        self.session = session
    }

    /// Opens the local catalog (if any), then checks for an update in the background. Only the first
    /// call does anything (an app, its App Intents and servers may all call it).
    public func start() {
        guard !started else { return }
        started = true
        loadLocal()
        checkForUpdates()
    }

    /// Checks for (and installs) a newer catalog. A running check is reused.
    @discardableResult
    public func checkForUpdates(force: Bool = false) -> Task<Void, Never> {
        if let task { return task }
        let task = Task { [weak self] in
            await self?.performUpdate(force: force)
            self?.task = nil
        }
        self.task = task
        return task
    }

    private func loadLocal() {
        state = .loading
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else { return }
        do {
            let opened = try BrickLink.Catalog(contentsOf: fileURL)
            supplement?.attach(to: opened)
            catalog = opened
            lastUpdated = Self.modificationDate(fileURL)
            state = .ready
        } catch {
            // A corrupt local file is useless; drop it so the update downloads afresh.
            try? FileManager.default.removeItem(at: fileURL)
            state = .error("\(error)")
        }
    }

    private func performUpdate(force: Bool) async {
        let hadCatalog = catalog != nil
        state = hadCatalog ? .updating : .loading
        let url = fileURL, source = source, session = session, supplement = supplement
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let result = try await source.update(catalogAt: url, force: force || !hadCatalog, session: session)
            if result == .updated || !hadCatalog {
                // The supplement is derived for this exact catalog before anyone can see it.
                let opened = try await Task.detached {
                    let opened = try BrickLink.Catalog(contentsOf: url)
                    supplement?.attach(to: opened)
                    return opened
                }.value
                catalog = opened
                lastUpdated = Self.modificationDate(url)
            }
            lastChecked = .now
            state = .ready
        } catch {
            // Keep serving the old catalog, if there is one.
            state = .error("\(error)")
        }
    }

    private static func modificationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}

/// A download that only happens when the remote file changed: ETag / Last-Modified validators are kept next to
/// the local file (`<file>.<remote file>.etag`, `….lastmodified`) and sent as `If-None-Match` / `If-Modified-Since`.
public struct ConditionalDownload: Sendable {
    public let remote: URL
    /// The local file the validators belong to.
    public let fileURL: URL

    public init(remote: URL, fileURL: URL) {
        self.remote = remote
        self.fileURL = fileURL
    }

    var etagURL: URL { validatorURL("etag") }
    var modifiedURL: URL { validatorURL("lastmodified") }

    private func validatorURL(_ kind: String) -> URL {
        fileURL.deletingLastPathComponent().appending(path: "\(fileURL.lastPathComponent).\(remote.lastPathComponent).\(kind)")
    }

    /// Downloads `remote` to a temporary file and hands it to `install` (which must move or copy it into place;
    /// the temporary file is deleted afterwards). Validators are saved only once `install` succeeds.
    /// Returns `.notModified` on HTTP 304. `force` (or a missing local file) sends no validators.
    public func run(force: Bool, session: URLSession = .shared,
                    install: (URL) throws -> Void) async throws -> BrickLink.CatalogUpdateResult {
        let fm = FileManager.default
        var request = URLRequest(url: remote)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if !force, fm.fileExists(atPath: fileURL.path(percentEncoded: false)) {
            if let etag = try? String(contentsOf: etagURL, encoding: .utf8), !etag.isEmpty {
                request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            }
            if let modified = try? String(contentsOf: modifiedURL, encoding: .utf8), !modified.isEmpty {
                request.setValue(modified, forHTTPHeaderField: "If-Modified-Since")
            }
        }

        let (download, response) = try await session.download(for: request)
        defer { try? fm.removeItem(at: download) }
        let http = response as? HTTPURLResponse
        if http?.statusCode == 304 { return .notModified }
        guard http?.statusCode == 200 else { throw BrickLink.CatalogError.download("HTTP \(http?.statusCode ?? 0)") }

        try install(download)
        for (header, url) in [("ETag", etagURL), ("Last-Modified", modifiedURL)] {
            if let value = http?.value(forHTTPHeaderField: header) {
                try? Data(value.utf8).write(to: url, options: .atomic)
            } else {
                try? fm.removeItem(at: url)
            }
        }
        return .updated
    }

    /// Validates `candidate` and swaps it in for `destination` (readers keep their map of the old inode).
    public static func replace(_ destination: URL, with candidate: URL,
                               validate: (URL) throws -> Void = { _ = try BrickLink.Catalog(contentsOf: $0) }) throws {
        try validate(candidate)
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path(percentEncoded: false)) {
            _ = try fm.replaceItemAt(destination, withItemAt: candidate)
        } else {
            try fm.moveItem(at: candidate, to: destination)
        }
    }
}
