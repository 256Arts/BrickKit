import Foundation

/// Memory, then disk, then the source: the layering every BrickKit cache shares.
///
/// Values found in memory or on disk are used while younger than `updateInterval`; older ones (and forced
/// updates) are fetched again through `CacheFetcher`, batched by a `BatchQueue`, with concurrent requests for
/// one key sharing a single fetch (`SharedFetches`). A source with no value for a key is remembered too, as an
/// entry without a value, so it isn't asked again until that entry is stale.
actor TieredCache<Key: Hashable & Sendable, Value: Sendable> {
    struct Entry: Sendable {
        /// `nil`: the source has nothing for this key.
        var value: Value?
        var fetched: Date
    }

    /// How values are kept on disk.
    struct Storage: Sendable {
        var directory: URL
        var fileExtension: String
        /// A unique, stable name per key (hashed into the file name).
        var name: @Sendable (Key) -> String
        var encode: @Sendable (Value) -> Data?
        var decode: @Sendable (Data) -> Value?
    }

    var updateInterval: TimeInterval
    private var memory: MemoryCache<Key, Entry>
    private let cost: @Sendable (Value?) -> Int
    private let storage: Storage?
    private let disk: DiskStore?
    private let queue: BatchQueue<Key, Value>
    private let fetches = SharedFetches<Key, Entry>()
    let now: @Sendable () -> Date

    /// - Parameters:
    ///   - storage: Where values persist; `nil` keeps them in memory only.
    ///   - memoryLimit: Total `cost` kept in memory.
    init(storage: Storage?, memoryLimit: Int, cost: @escaping @Sendable (Value?) -> Int = { _ in 1 },
         updateInterval: TimeInterval, fetcher: CacheFetcher<Key, Value>, now: @escaping @Sendable () -> Date = { .now }) {
        self.storage = storage
        disk = storage.map { DiskStore(directory: $0.directory, fileExtension: $0.fileExtension) }
        memory = MemoryCache(maxCost: memoryLimit)
        self.cost = cost
        self.updateInterval = updateInterval
        queue = BatchQueue(fetcher)
        self.now = now
    }

    func setUpdateInterval(_ interval: TimeInterval) { updateInterval = interval }

    func isStale(_ entry: Entry) -> Bool { now().timeIntervalSince(entry.fetched) >= updateInterval }

    /// What memory or disk holds for `key`, however old. Never fetches.
    func cached(_ key: Key) -> Entry? {
        if let entry = memory.value(for: key) { return entry }
        guard let storage, let record = disk?.read(storage.name(key), now: now()) else { return nil }
        let value = record.data.flatMap(storage.decode)
        // An unreadable file is a miss, not a remembered "nothing".
        if record.data != nil, value == nil { return nil }
        let entry = Entry(value: value, fetched: record.date)
        memory.insert(entry, for: key, cost: cost(value))
        return entry
    }

    /// The cached entry while it's fresh, else a fetched one.
    /// - Parameter urgent: Jump the queue of keys waiting to be fetched.
    func entry(for key: Key, forceUpdate: Bool = false, urgent: Bool = false) async throws -> Entry {
        if !forceUpdate, let entry = cached(key), !isStale(entry) { return entry }
        let (queue, disk, storage, now) = (queue, disk, storage, now)
        let entry = try await fetches.value(for: key) {
            let entry = Entry(value: try await queue.value(for: key, urgent: urgent), fetched: now())
            if let disk, let storage {
                switch entry.value {
                case nil:
                    disk.write(.init(data: nil, date: entry.fetched), for: storage.name(key))
                case let value?:
                    // A value that can't be encoded stays in memory only.
                    if let data = storage.encode(value), !data.isEmpty {
                        disk.write(.init(data: data, date: entry.fetched), for: storage.name(key))
                    }
                }
            }
            return entry
        }
        memory.insert(entry, for: key, cost: cost(entry.value))
        return entry
    }

    /// Entries for many keys at once (fetched concurrently, so they batch); keys that fail are left out.
    func entries(for keys: [Key], forceUpdate: Bool = false) async -> [Key: Entry] {
        var result: [Key: Entry] = [:]
        var missing: [Key] = []
        for key in Set(keys) {
            if !forceUpdate, let entry = cached(key), !isStale(entry) { result[key] = entry } else { missing.append(key) }
        }
        await withTaskGroup(of: (Key, Entry?).self) { group in
            for key in missing {
                group.addTask { (key, try? await self.entry(for: key, forceUpdate: forceUpdate)) }
            }
            for await (key, entry) in group { result[key] = entry }
        }
        return result
    }

    /// Cancels every fetch in progress; their callers get a `CancellationError`.
    func cancelAll() { fetches.cancelAll() }

    func clearMemory() { memory.removeAll() }

    func removeAll() {
        memory.removeAll()
        disk?.removeAll()
    }

    func trimDisk(toBytes bytes: Int) { disk?.trim(toBytes: bytes) }

    var diskSize: Int { disk?.size ?? 0 }
}
