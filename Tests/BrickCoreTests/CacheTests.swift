import Foundation
import Synchronization
import Testing
@testable import BrickCore

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "BrickKitCacheTests-\(UUID())", directoryHint: .isDirectory)
}

/// A clock tests move by hand.
private final class Clock: Sendable {
    private let time = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { time.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { time.withLock { $0 += seconds } }
}

/// Records every batch a fetcher is asked for.
private final class Recorder<Key: Hashable & Sendable>: Sendable {
    private let log = Mutex<[[Key]]>([])
    var batches: [[Key]] { log.withLock { $0 } }
    func record(_ keys: [Key]) { log.withLock { $0.append(keys) } }
}

@Suite struct DiskStoreTests {
    @Test func oneFilePerEntryWithItsDate() throws {
        let store = DiskStore(directory: temporaryDirectory(), fileExtension: "json")
        let fetched = Date(timeIntervalSince1970: 1_700_000_000)
        store.write(.init(data: Data("{}".utf8), date: fetched), for: "P/3001/5")
        store.write(.init(data: nil, date: fetched), for: "P/3001/6")

        let url = store.fileURL(for: "P/3001/5")
        #expect(try String(contentsOf: url, encoding: .utf8) == "{}")
        #expect(url.pathExtension == "json" && url.deletingLastPathComponent().lastPathComponent == String(url.lastPathComponent.prefix(2)))
        #expect(store.read("P/3001/5")?.data == Data("{}".utf8))
        #expect(store.read("P/3001/5")?.date == fetched)
        let missing = try #require(store.read("P/3001/6"))
        #expect(missing.data == nil && missing.date == fetched)
        #expect(store.read("P/3001/7") == nil)

        store.remove("P/3001/5")
        #expect(store.read("P/3001/5") == nil)
        store.removeAll()
        #expect(store.read("P/3001/6") == nil && store.size == 0)
    }

    @Test func trimDropsLeastRecentlyUsed() {
        let store = DiskStore(directory: temporaryDirectory(), fileExtension: "bin")
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        for (i, name) in ["a", "b", "c"].enumerated() {
            store.write(.init(data: Data(repeating: 1, count: 10_000), date: start + Double(i)), for: name)
        }
        _ = store.read("a", now: start + 100) // "a" is now the most recently used
        let total = store.size
        #expect(total >= 30_000)
        store.trim(toBytes: total - 1)
        #expect(store.read("b") == nil)
        #expect(store.read("a") != nil && store.read("c") != nil)
        store.trim(toBytes: 0)
        #expect(store.size == 0)
    }
}

@Suite struct TieredCacheTests {
    private func makeCache(directory: URL?, clock: Clock, recorder: Recorder<String>,
                           values: [String: Int], fails: Bool = false) -> TieredCache<String, Int> {
        let storage = directory.map {
            TieredCache<String, Int>.Storage(directory: $0, fileExtension: "txt", name: { $0 },
                                             encode: { Data(String($0).utf8) }, decode: { Int(String(decoding: $0, as: UTF8.self)) })
        }
        let fetcher = CacheFetcher<String, Int>(maxBatchSize: { 10 }, maxConcurrentBatches: 1, partition: { _ in 0 }) { keys in
            recorder.record(keys)
            try await Task.sleep(for: .milliseconds(20))
            if fails { throw BrickLink.FetchError.http(500) }
            return values.filter { keys.contains($0.key) }
        }
        return TieredCache(storage: storage, memoryLimit: 100, updateInterval: 60, fetcher: fetcher, now: { clock.now })
    }

    @Test func memoryThenDiskThenSource() async throws {
        let directory = temporaryDirectory(), clock = Clock(), recorder = Recorder<String>()
        let cache = makeCache(directory: directory, clock: clock, recorder: recorder, values: ["a": 1])
        #expect(try await cache.entry(for: "a").value == 1)
        #expect(try await cache.entry(for: "a").value == 1)
        #expect(recorder.batches.count == 1)

        // A new cache over the same directory reads the file instead of fetching.
        let reopened = makeCache(directory: directory, clock: clock, recorder: recorder, values: ["a": 2])
        #expect(try await reopened.entry(for: "a").value == 1)
        #expect(recorder.batches.count == 1)

        // Stale: fetched again.
        clock.advance(61)
        #expect(try await reopened.entry(for: "a").value == 2)
        #expect(recorder.batches.count == 2)
        #expect(try await reopened.entry(for: "a", forceUpdate: true).value == 2)
        #expect(recorder.batches.count == 3)
    }

    @Test func missingValuesAreRememberedUntilStale() async throws {
        let directory = temporaryDirectory(), clock = Clock(), recorder = Recorder<String>()
        let cache = makeCache(directory: directory, clock: clock, recorder: recorder, values: [:])
        #expect(try await cache.entry(for: "gone").value == nil)
        let reopened = makeCache(directory: directory, clock: clock, recorder: recorder, values: [:])
        let remembered = try #require(await reopened.cached("gone"))
        #expect(remembered.value == nil)
        _ = try await reopened.entry(for: "gone")
        #expect(recorder.batches.count == 1)
        clock.advance(60)
        _ = try await reopened.entry(for: "gone")
        #expect(recorder.batches.count == 2)
    }

    @Test func failuresAreNotCached() async throws {
        let clock = Clock(), recorder = Recorder<String>()
        let cache = makeCache(directory: nil, clock: clock, recorder: recorder, values: ["a": 1], fails: true)
        await #expect(throws: BrickLink.FetchError.http(500)) { try await cache.entry(for: "a") }
        #expect(await cache.cached("a") == nil)
    }

    @Test func concurrentRequestsShareFetchesAndBatch() async throws {
        let clock = Clock(), recorder = Recorder<String>()
        let values = Dictionary(uniqueKeysWithValues: (0 ..< 30).map { ("k\($0)", $0) })
        let cache = makeCache(directory: nil, clock: clock, recorder: recorder, values: values)
        let keys = (0 ..< 30).map { "k\($0)" } + ["k0", "k1"]
        let entries = await cache.entries(for: keys)
        #expect(entries.count == 30 && entries["k7"]?.value == 7)
        let fetched = recorder.batches.flatMap(\.self)
        #expect(fetched.count == 30 && Set(fetched).count == 30) // each key once
        #expect(recorder.batches.allSatisfy { $0.count <= 10 })
        #expect(recorder.batches.count < 30) // batched, not one by one
    }
}

@Suite struct BatchQueueTests {
    @Test func batchesStayInOnePartitionAndSize() async throws {
        let recorder = Recorder<Int>()
        let queue = BatchQueue(CacheFetcher<Int, Int>(maxBatchSize: { 3 }, maxConcurrentBatches: 1, partition: { $0 % 2 }) { keys in
            recorder.record(keys)
            try await Task.sleep(for: .milliseconds(10))
            return Dictionary(uniqueKeysWithValues: keys.map { ($0, $0 * 10) })
        })
        let results = await withTaskGroup(of: (Int, Int?).self) { group in
            for key in 0 ..< 20 { group.addTask { (key, try? await queue.value(for: key)) } }
            return await group.reduce(into: [Int: Int?]()) { $0[$1.0] = $1.1 }
        }
        #expect(results.count == 20 && results.allSatisfy { $0.value == $0.key * 10 })
        #expect(recorder.batches.allSatisfy { batch in batch.count <= 3 && Set(batch.map { $0 % 2 }).count == 1 })
        #expect(recorder.batches.flatMap(\.self).count == 20)
    }

    @Test func urgentRequestsGoFirst() async throws {
        let recorder = Recorder<Int>()
        let gate = Mutex(false)
        let queue = BatchQueue(CacheFetcher<Int, Int>(maxBatchSize: { 1 }, maxConcurrentBatches: 1, partition: { _ in 0 }) { keys in
            recorder.record(keys)
            while !gate.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            return [keys[0]: keys[0]]
        })
        let first = Task { try await queue.value(for: 0) }
        while recorder.batches.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let later = Task { try await queue.value(for: 1) }
        try await Task.sleep(for: .milliseconds(20))
        let urgent = Task { try await queue.value(for: 2, urgent: true) }
        try await Task.sleep(for: .milliseconds(20))
        gate.withLock { $0 = true }
        _ = try await (first.value, later.value, urgent.value)
        #expect(recorder.batches == [[0], [2], [1]])
    }

    @Test func cancelledRequestsLeaveTheQueue() async throws {
        let recorder = Recorder<Int>()
        let gate = Mutex(false)
        let queue = BatchQueue(CacheFetcher<Int, Int>(maxBatchSize: { 5 }, maxConcurrentBatches: 1, partition: { _ in 0 }) { keys in
            recorder.record(keys)
            while !gate.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            return [:]
        })
        let first = Task { try await queue.value(for: 0) }
        while recorder.batches.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let cancelled = Task { try await queue.value(for: 1) }
        let kept = Task { try await queue.value(for: 2) }
        try await Task.sleep(for: .milliseconds(20))
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        try await Task.sleep(for: .milliseconds(20))
        gate.withLock { $0 = true }
        #expect(try await first.value == nil)
        #expect(try await kept.value == nil)
        #expect(recorder.batches == [[0], [2]])
    }
}

@Suite struct PictureAndPriceGuideCacheTests {
    private static let png: Data = {
        // A 1×1 PNG.
        Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==")!
    }()

    @Test func picturesAreStoredAsPNGFiles() async throws {
        let directory = temporaryDirectory()
        let known = BrickLink.Picture.Key(itemTypeID: "P", itemID: "3001", colorID: 5)
        let unknown = BrickLink.Picture.Key(itemTypeID: "P", itemID: "nope", colorID: 5)
        let cache = BrickLink.PictureCache(directory: directory, memoryLimit: 1 << 20, updateInterval: 60,
                                           fetcher: .single(concurrency: 2) { $0 == known ? Self.png : nil })
        let picture = try await cache.picture(for: known)
        #expect(picture.exists && picture.pixelSize == CGSize(width: 1, height: 1))
        #expect(try await !cache.picture(for: unknown).exists)
        #expect(await !cache.isUpdateNeeded(picture))

        let store = DiskStore(directory: directory, fileExtension: "png")
        #expect(store.read(known.cacheID)?.data == Self.png)
        #expect(store.read(unknown.cacheID).map { $0.data == nil } == true)
        #expect(await cache.diskCacheSize > 0)

        // A damaged file reads as not cached.
        try Data("<html>".utf8).write(to: store.fileURL(for: known.cacheID))
        await cache.clearMemoryCache()
        #expect(await cache.cachedPicture(for: known) == nil)
        await cache.removeAll()
        #expect(await cache.diskCacheSize == 0)
    }

    private final class Provider: BrickLink.PriceGuideProvider {
        let maxBatchSize = 2
        let calls = Recorder<BrickLink.PriceGuide.Key>()
        func priceGuides(for keys: [BrickLink.PriceGuide.Key], vatType: BrickLink.VatType) async throws
            -> [BrickLink.PriceGuide.Key: BrickLink.PriceGuide.Data] {
            calls.record(keys)
            var data = BrickLink.PriceGuide.Data()
            data.currentNew.lots = 3
            return Dictionary(uniqueKeysWithValues: keys.filter { $0.itemID != "nope" }.map { ($0, data) })
        }
    }

    @Test func priceGuidesBatchPerVatType() async throws {
        let directory = temporaryDirectory()
        let provider = Provider()
        let cache = BrickLink.PriceGuideCache(provider: nil, directory: directory, updateInterval: 60, now: { .now })
        let key = BrickLink.PriceGuide.Key(itemTypeID: "P", itemID: "3001", colorID: 5)
        await #expect(throws: BrickLink.FetchError.noProvider) { try await cache.priceGuide(for: key) }

        cache.setProvider(provider)
        var keys = (1 ... 4).map { BrickLink.PriceGuide.Key(itemTypeID: "P", itemID: "300\($0)", colorID: 5) }
        keys += keys.map { BrickLink.PriceGuide.Key(itemTypeID: $0.itemTypeID, itemID: $0.itemID, colorID: 5, vatType: .eu) }
        keys.append(BrickLink.PriceGuide.Key(itemTypeID: "P", itemID: "nope", colorID: 5))
        let guides = await cache.priceGuides(for: keys)
        #expect(guides.count == 8 && guides[key]?.data.currentNew.lots == 3)
        #expect(provider.calls.batches.allSatisfy { $0.count <= 2 && Set($0.map(\.vatType)).count == 1 })
        #expect(provider.calls.batches.flatMap(\.self).count == 9)

        #expect(try await cache.priceGuide(for: keys[8]) == nil) // remembered: the provider has none
        #expect(provider.calls.batches.flatMap(\.self).count == 9)
        #expect(await cache.cachedPriceGuides(for: keys).count == 8)

        // Stored as readable JSON.
        let file = DiskStore(directory: directory, fileExtension: "json").fileURL(for: key.cacheID)
        let json = try String(contentsOf: file, encoding: .utf8)
        #expect(json.contains("\"currentNew\"") && json.contains("\"l\":3"))
    }
}
