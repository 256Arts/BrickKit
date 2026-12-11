import Foundation
import Synchronization

extension BrickLink {
    /// Price guides from a `PriceGuideProvider`, kept in memory and as JSON files in `Caches/BrickKit/PriceGuides`.
    ///
    /// Requests are batched up to the provider's `maxBatchSize`, each batch for one VAT type. An item and color the
    /// provider has no price guide for is remembered as such (the result is `nil`) until it's due for an update.
    public final class PriceGuideCache: Sendable {
        public static let defaultUpdateInterval: TimeInterval = 10 * 86_400

        /// `Caches/BrickKit/PriceGuides`
        public static var defaultDirectory: URL {
            URL.cachesDirectory.appending(path: "BrickKit/PriceGuides", directoryHint: .isDirectory)
        }

        /// Batches in flight at once.
        static let concurrentBatches = 2

        private let source: ProviderBox
        private let cache: TieredCache<PriceGuide.Key, PriceGuide.Data>

        /// - Parameter directory: Where price guides are stored; `nil` keeps them in memory only.
        public convenience init(provider: (any PriceGuideProvider)?, directory: URL? = PriceGuideCache.defaultDirectory,
                                updateInterval: TimeInterval = PriceGuideCache.defaultUpdateInterval) {
            self.init(provider: provider, directory: directory, updateInterval: updateInterval, now: { .now })
        }

        init(provider: (any PriceGuideProvider)?, directory: URL?, updateInterval: TimeInterval,
             now: @escaping @Sendable () -> Date) {
            let source = ProviderBox(provider)
            self.source = source
            let storage = directory.map {
                TieredCache<PriceGuide.Key, PriceGuide.Data>.Storage(
                    directory: $0, fileExtension: "json", name: { $0.cacheID },
                    encode: { try? JSONEncoder().encode($0) },
                    decode: { try? JSONDecoder().decode(PriceGuide.Data.self, from: $0) })
            }
            let current: @Sendable () -> (any PriceGuideProvider)? = { source.value }
            let fetcher = CacheFetcher<PriceGuide.Key, PriceGuide.Data>(
                maxBatchSize: { current()?.maxBatchSize ?? 1 },
                maxConcurrentBatches: Self.concurrentBatches,
                partition: { $0.vatType.rawValue },
                fetch: { keys in
                    guard let provider = current() else { throw FetchError.noProvider }
                    guard let vatType = keys.first?.vatType else { return [:] }
                    return try await provider.priceGuides(for: keys, vatType: vatType)
                })
            cache = TieredCache(storage: storage, memoryLimit: 20_000, updateInterval: updateInterval, fetcher: fetcher, now: now)
        }

        /// The source of new price guides; without one, fetches fail with `FetchError.noProvider`.
        public var provider: (any PriceGuideProvider)? { source.value }

        public func setProvider(_ provider: (any PriceGuideProvider)?) { source.value = provider }

        /// How old a price guide may get before it's fetched again.
        public func setUpdateInterval(_ interval: TimeInterval) async { await cache.setUpdateInterval(interval) }

        /// The stored price guide, however old. Never fetches. `nil` also when the provider is known to have none.
        public func cachedPriceGuide(for key: PriceGuide.Key) async -> PriceGuide? {
            await cache.cached(key).flatMap { PriceGuide(key: key, entry: $0) }
        }

        /// The stored price guides of `keys` that exist, however old. Never fetches.
        public func cachedPriceGuides(for keys: some Sequence<PriceGuide.Key>) async -> [PriceGuide.Key: PriceGuide] {
            var result: [PriceGuide.Key: PriceGuide] = [:]
            for key in keys {
                if let guide = await cachedPriceGuide(for: key) { result[key] = guide }
            }
            return result
        }

        /// The stored price guide while it's current, else a fetched one; `nil` if the provider has none.
        /// - Parameter urgent: Fetch ahead of price guides already waiting (something on screen needs it).
        public func priceGuide(for key: PriceGuide.Key, forceUpdate: Bool = false, urgent: Bool = false) async throws -> PriceGuide? {
            PriceGuide(key: key, entry: try await cache.entry(for: key, forceUpdate: forceUpdate, urgent: urgent))
        }

        /// The price guide of `item` in `color`; `nil` for items without a type, or if the provider has none.
        public func priceGuide(for item: Item, color: Color?, vatType: VatType = .excluded,
                               forceUpdate: Bool = false, urgent: Bool = false) async throws -> PriceGuide? {
            guard let key = PriceGuide.Key(item: item, color: color, vatType: vatType) else { return nil }
            return try await priceGuide(for: key, forceUpdate: forceUpdate, urgent: urgent)
        }

        /// Price guides for many keys, fetched in batches. Keys that fail or have none are left out.
        public func priceGuides(for keys: some Sequence<PriceGuide.Key>, forceUpdate: Bool = false) async -> [PriceGuide.Key: PriceGuide] {
            var result: [PriceGuide.Key: PriceGuide] = [:]
            for (key, entry) in await cache.entries(for: Array(keys), forceUpdate: forceUpdate) {
                result[key] = PriceGuide(key: key, entry: entry)
            }
            return result
        }

        /// Whether a price guide is old enough to fetch again.
        public func isUpdateNeeded(_ guide: PriceGuide) async -> Bool {
            await cache.isStale(.init(value: guide.data, fetched: guide.lastUpdated))
        }

        public func cancelAll() async { await cache.cancelAll() }

        public func clearMemoryCache() async { await cache.clearMemory() }

        /// Forgets every price guide, in memory and on disk.
        public func removeAll() async { await cache.removeAll() }

        /// Deletes the least recently used price guides until the rest take at most `bytes`.
        public func trimDiskCache(toBytes bytes: Int) async { await cache.trimDisk(toBytes: bytes) }

        /// Bytes the stored price guides take.
        public var diskCacheSize: Int { get async { await cache.diskSize } }
    }
}

/// The provider, swappable while fetches read it.
private final class ProviderBox: Sendable {
    private let mutex: Mutex<(any BrickLink.PriceGuideProvider)?>
    init(_ provider: (any BrickLink.PriceGuideProvider)?) { mutex = Mutex(provider) }
    var value: (any BrickLink.PriceGuideProvider)? {
        get { mutex.withLock { $0 } }
        set { mutex.withLock { $0 = newValue } }
    }
}

extension BrickLink.PriceGuide {
    /// `nil` for an entry that remembers the provider had nothing.
    init?(key: Key, entry: TieredCache<Key, Data>.Entry) {
        guard let data = entry.value else { return nil }
        self.init(key: key, data: data, lastUpdated: entry.fetched)
    }
}
