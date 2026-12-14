import BrickCore
import Foundation

/// Fills `CatalogSupplement` from BrickLink's API, each item once: `item(typeID:id:)` for the name, weight, category
/// and year, plus `subsets` for the inventory of an item the catalog doesn't have at all (items it does have keep
/// their own inventories; only their missing weights are fetched).
///
/// BrickLink gives each member 5,000 calls a day and price guides need four each, so the fetcher spends at most
/// `dailyLimit` of them per day on the supplement.
public struct CatalogSupplementFetcher: Sendable {
    public struct Report: Sendable, Equatable {
        /// Items now in the supplement.
        public var fetched = 0
        /// Items BrickLink doesn't have.
        public var missing = 0
        /// Items left for later because the day's allowance ran out or a request failed.
        public var deferred = 0
        public var budgetExhausted = false
        public var error: String?
    }

    public let client: BrickLinkAPIClient
    public let supplement: CatalogSupplement
    public var dailyLimit: Int
    /// Items fetched at once.
    public var concurrency: Int
    /// Parts of a fetched inventory unknown to the catalog that are looked up too (the rest stay out).
    public var maxPartLookups: Int

    public init(client: BrickLinkAPIClient, supplement: CatalogSupplement, dailyLimit: Int = 500,
                concurrency: Int = 4, maxPartLookups: Int = 25) {
        self.client = client
        self.supplement = supplement
        self.dailyLimit = dailyLimit
        self.concurrency = max(concurrency, 1)
        self.maxPartLookups = maxPartLookups
    }

    /// What `keys` still need from BrickLink, in order and without repeats.
    public func pending(_ keys: some Sequence<BrickLink.ItemKey>, catalog: BrickLink.Catalog) -> [BrickLink.ItemKey] {
        var seen = Set<BrickLink.ItemKey>()
        return keys.filter { key in
            guard seen.insert(key).inserted, !supplement.isMissing(key), catalog.itemType(id: key.typeID) != nil else { return false }
            if let own = catalog.ownItem(typeID: key.typeID, id: key.id) {
                return own.weight == 0 && supplement.entry(key) == nil && own.itemType?.hasWeight != false
            }
            guard let entry = supplement.entry(key) else { return true }
            return entry.parts == nil && catalog.itemType(id: key.typeID)?.hasInventories == true
        }
    }

    /// Fetches what `keys` need (at most `limit` items), saving as it goes. Never throws: what couldn't be
    /// fetched is in the report.
    @discardableResult
    public func fill(_ keys: some Sequence<BrickLink.ItemKey>, catalog: BrickLink.Catalog, limit: Int? = nil) async -> Report {
        var report = Report()
        let all = pending(keys, catalog: catalog)
        let work = limit.map { Array(all.prefix($0)) } ?? all
        var next = 0
        while next < work.count {
            let batch = work[next ..< min(next + concurrency, work.count)]
            next += batch.count
            let results = await withTaskGroup(of: Result<Fetched, any Error>.self) { group in
                for key in batch { group.addTask { await Result { try await fetch(key, catalog: catalog) } } }
                return await group.reduce(into: []) { $0.append($1) }
            }
            var entries: [BrickLink.SupplementEntry] = [], missing: [BrickLink.ItemKey] = []
            for result in results {
                switch result {
                case let .success(fetched):
                    entries += fetched.entries
                    missing += fetched.missing
                case let .failure(error):
                    if error is BudgetExhausted { report.budgetExhausted = true } else { report.error = "\(error)" }
                }
            }
            do { try supplement.store(entries, missing: missing) } catch { report.error = "\(error)" }
            report.fetched += entries.count
            report.missing += missing.count
            if report.budgetExhausted || report.error != nil { break }
        }
        report.deferred = max(all.count - report.fetched - report.missing, 0)
        return report
    }

    // MARK: One item

    private struct BudgetExhausted: Error {}
    private struct Fetched: Sendable {
        var entries: [BrickLink.SupplementEntry] = []
        var missing: [BrickLink.ItemKey] = []
    }

    private func call<T: Sendable>(_ request: () async throws -> T) async throws -> T {
        guard supplement.reserveCalls(1, limit: dailyLimit) else { throw BudgetExhausted() }
        return try await request()
    }

    private static func isNotFound(_ error: any Error) -> Bool {
        switch error as? BrickLinkAPIClient.APIError {
        case .http(404), .api(code: 404, _, _): true
        default: false
        }
    }

    private func info(_ key: BrickLink.ItemKey) async throws -> BrickLink.SupplementEntry? {
        do {
            let info = try await call { try await client.item(typeID: key.typeID, id: key.id) }
            return BrickLink.SupplementEntry(
                typeID: key.typeID, id: key.id, name: BrickLink.unescapingHTML(info.name), weight: max(info.weight?.value ?? 0, 0),
                categoryID: info.categoryId.flatMap { $0 >= 0 ? UInt32($0) : nil },
                yearReleased: info.yearReleased.flatMap { $0 > 0 ? $0 : nil })
        } catch where Self.isNotFound(error) {
            return nil
        }
    }

    private func fetch(_ key: BrickLink.ItemKey, catalog: BrickLink.Catalog) async throws -> Fetched {
        var result = Fetched()
        let known = catalog.ownItem(typeID: key.typeID, id: key.id) != nil
        var cached = supplement.entry(key)
        if cached == nil { cached = try await info(key) }
        guard var entry = cached else {
            result.missing = [key]
            return result
        }
        if !known, catalog.itemType(id: key.typeID)?.hasInventories == true {
            do {
                let groups = try await call { try await client.subsets(typeID: key.typeID, id: key.id) }
                entry.parts = Self.parts(groups)
            } catch where Self.isNotFound(error) {
                entry.parts = []
            }
        }
        result.entries = [entry]
        // Parts the catalog has never heard of need a name and weight too, or the inventory couldn't point at them.
        var lookups = 0
        for part in entry.parts ?? [] {
            guard let typeID = part.typeID.first else { continue }
            let partKey = BrickLink.ItemKey(typeID: typeID, id: part.id)
            guard catalog.item(typeID: typeID, id: part.id) == nil, supplement.entry(partKey) == nil, !supplement.isMissing(partKey),
                  !result.entries.contains(where: { $0.key == partKey }), !result.missing.contains(partKey),
                  lookups < maxPartLookups else { continue }
            lookups += 1
            if let found = try await info(partKey) { result.entries.append(found) } else { result.missing.append(partKey) }
        }
        return result
    }

    static func parts(_ groups: [SubsetEntry]) -> [BrickLink.SupplementEntry.Part] {
        groups.flatMap { group in
            group.entries.flatMap { entry -> [BrickLink.SupplementEntry.Part] in
                guard let typeID = entry.item.typeID, let color = UInt32(exactly: entry.colorId) else { return [] }
                var parts: [BrickLink.SupplementEntry.Part] = []
                for (quantity, isExtra) in [(entry.quantity, false), (entry.extraQuantity, true)] where quantity > 0 {
                    parts.append(.init(typeID: typeID, id: entry.item.no, colorID: color, quantity: quantity, isExtra: isExtra,
                                       isAlternate: entry.isAlternate, isCounterPart: entry.isCounterpart, matchNo: group.matchNo))
                }
                return parts
            }
        }
    }
}

extension BrickLink {
    /// Decodes the HTML entities BrickLink's API leaves in names (`&#40;`, `&amp;`, `&quot;`).
    public static func unescapingHTML(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
        var result = "", rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            rest = rest[amp...]
            if let semicolon = rest.prefix(12).firstIndex(of: ";") {
                let body = rest[rest.index(after: rest.startIndex) ..< semicolon]
                var decoded: String?
                if body.hasPrefix("#") {
                    let digits = body.dropFirst()
                    let value = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                    decoded = value.flatMap(Unicode.Scalar.init).map { String($0) }
                } else {
                    decoded = named[String(body)]
                }
                if let decoded {
                    result += decoded
                    rest = rest[rest.index(after: semicolon)...]
                    continue
                }
            }
            result.append("&")
            rest = rest.dropFirst()
        }
        return result + rest
    }
}
