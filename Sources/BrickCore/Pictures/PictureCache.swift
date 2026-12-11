import Foundation

extension BrickLink {
    /// Item pictures from BrickLink's image server, kept in memory and as PNG files in `Caches/BrickKit/Pictures`.
    /// Downloads get their white background made transparent; a picture BrickLink doesn't have is remembered as
    /// missing (`Picture.exists` is false) until it's due for an update.
    public final class PictureCache: Sendable {
        public static let defaultUpdateInterval: TimeInterval = 120 * 86_400

        /// `Caches/BrickKit/Pictures`
        public static var defaultDirectory: URL {
            URL.cachesDirectory.appending(path: "BrickKit/Pictures", directoryHint: .isDirectory)
        }

        /// Downloads at once.
        static let concurrentDownloads = 6

        private let cache: TieredCache<Picture.Key, Data>

        /// - Parameters:
        ///   - directory: Where pictures are stored; `nil` keeps them in memory only.
        ///   - memoryLimit: Bytes of encoded pictures kept in memory.
        public convenience init(directory: URL? = PictureCache.defaultDirectory, session: URLSession = .shared,
                                memoryLimit: Int = 64 << 20, updateInterval: TimeInterval = PictureCache.defaultUpdateInterval) {
            self.init(directory: directory, memoryLimit: memoryLimit, updateInterval: updateInterval,
                      fetcher: .single(concurrency: Self.concurrentDownloads) { try await Self.download($0, session: session) })
        }

        init(directory: URL?, memoryLimit: Int, updateInterval: TimeInterval, fetcher: CacheFetcher<Picture.Key, Data>,
             now: @escaping @Sendable () -> Date = { .now }) {
            let storage = directory.map {
                TieredCache<Picture.Key, Data>.Storage(directory: $0, fileExtension: "png", name: { $0.cacheID },
                                                       encode: { $0 }, decode: { Picture.isImage($0) ? $0 : nil })
            }
            cache = TieredCache(storage: storage, memoryLimit: memoryLimit, cost: { ($0?.count ?? 0) + 64 },
                                updateInterval: updateInterval, fetcher: fetcher, now: now)
        }

        /// How old a picture may get before it's downloaded again.
        public func setUpdateInterval(_ interval: TimeInterval) async { await cache.setUpdateInterval(interval) }

        /// The stored picture, however old. Never downloads.
        public func cachedPicture(for key: Picture.Key) async -> Picture? {
            await cache.cached(key).map { Picture(key: key, entry: $0) }
        }

        /// The stored picture while it's current, else a download.
        public func picture(for key: Picture.Key, forceUpdate: Bool = false) async throws -> Picture {
            Picture(key: key, entry: try await cache.entry(for: key, forceUpdate: forceUpdate))
        }

        /// The picture of `item` in `color` (default: the item's default color); `nil` for items without a type.
        public func picture(for item: Item, color: Color? = nil, forceUpdate: Bool = false) async throws -> Picture? {
            guard let key = Picture.Key(item: item, color: color) else { return nil }
            return try await picture(for: key, forceUpdate: forceUpdate)
        }

        /// Whether a picture is old enough to download again.
        public func isUpdateNeeded(_ picture: Picture) async -> Bool {
            await cache.isStale(.init(value: picture.data, fetched: picture.lastUpdated))
        }

        public func cancelAll() async { await cache.cancelAll() }

        public func clearMemoryCache() async { await cache.clearMemory() }

        /// Forgets every picture, in memory and on disk.
        public func removeAll() async { await cache.removeAll() }

        /// Deletes the least recently shown pictures until the rest take at most `bytes`.
        public func trimDiskCache(toBytes bytes: Int) async { await cache.trimDisk(toBytes: bytes) }

        /// Bytes the stored pictures take.
        public var diskCacheSize: Int { get async { await cache.diskSize } }

        /// The PNG for `key`; `nil` when BrickLink has none (404).
        static func download(_ key: Picture.Key, session: URLSession) async throws -> Data? {
            let (data, response) = try await session.data(from: key.url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            if status == 404 { return nil }
            guard (200 ..< 300).contains(status) else { throw FetchError.http(status) }
            guard Picture.isImage(data) else { throw FetchError.invalidData("not an image (\(data.count) bytes)") }
            return Picture.removingWhiteBackground(from: data) ?? data
        }
    }
}

extension BrickLink.Picture {
    init(key: Key, entry: TieredCache<Key, Data>.Entry) {
        self.init(key: key, data: entry.value, lastUpdated: entry.fetched)
    }
}
