import Foundation

extension BrickLink {
    /// Where `PriceGuideCache` gets price guides from: BrickLink's official Store API (`BrickLinkAPI`) or
    /// another source. The cache batches requests up to `maxBatchSize`, one VAT type per batch.
    public protocol PriceGuideProvider: Sendable {
        /// Most keys per `priceGuides(for:vatType:)` call (1 for APIs without batch requests).
        var maxBatchSize: Int { get }
        /// How long a request may wait for others to join its batch.
        var maxBatchAge: Duration { get }
        /// Price guides for `keys` (all with `vatType`), in USD. Keys without a reply are missing from the result.
        func priceGuides(for keys: [PriceGuide.Key], vatType: VatType) async throws -> [PriceGuide.Key: PriceGuide.Data]
    }

    /// BrickLink's API name for an item type (`P` → `PART`), shared by its REST APIs.
    public static func apiItemType(_ id: Character) -> String? {
        switch id {
        case "B": "BOOK"
        case "C": "CATALOG"
        case "G": "GEAR"
        case "I": "INSTRUCTION"
        case "M": "MINIFIG"
        case "O": "ORIGINAL_BOX"
        case "P": "PART"
        case "S": "SET"
        default: nil
        }
    }

    /// The item type code for a BrickLink API name (`PART` → `P`).
    public static func itemTypeID(apiItemType: String) -> Character? {
        ["B", "C", "G", "I", "M", "O", "P", "S"].first { BrickLink.apiItemType($0) == apiItemType }
    }
}

extension BrickLink.PriceGuideProvider {
    public var maxBatchAge: Duration { .milliseconds(150) }
}
