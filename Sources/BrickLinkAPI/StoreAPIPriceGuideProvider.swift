import BrickCore
import Foundation

/// Price guides from the official Store API. It has no batch endpoint: each price guide is four requests (sold and
/// for sale, new and used), so it counts quickly against BrickLink's 5,000 requests a day — cache generously.
public struct StoreAPIPriceGuideProvider: BrickLink.PriceGuideProvider {
    public let client: BrickLinkAPIClient
    /// Price guides fetched at once (each is 4 concurrent requests).
    public let maxBatchSize: Int

    public init(client: BrickLinkAPIClient, maxBatchSize: Int = 4) {
        self.client = client
        self.maxBatchSize = maxBatchSize
    }

    public func priceGuides(for keys: [BrickLink.PriceGuide.Key], vatType: BrickLink.VatType) async throws
        -> [BrickLink.PriceGuide.Key: BrickLink.PriceGuide.Data] {
        let client = client
        return try await withThrowingTaskGroup(of: (BrickLink.PriceGuide.Key, BrickLink.PriceGuide.Data)?.self) { group in
            for key in keys {
                group.addTask {
                    var data = BrickLink.PriceGuide.Data()
                    for (time, guide) in [(BrickLink.PriceGuide.Time.recentSales, PriceGuideType.sold), (.current, .stock)] {
                        for condition in [BrickLink.Condition.new, .used] {
                            do {
                                let reply = try await client.priceGuide(typeID: key.itemTypeID, id: key.itemID, colorID: key.colorID,
                                                                        guide: guide, condition: condition, vatType: vatType)
                                data[time, condition] = reply.stats
                            } catch BrickLinkAPIClient.APIError.api(code: 404, _, _) {
                                return nil // unknown item or color: leave it out
                            }
                        }
                    }
                    return (key, data)
                }
            }
            var result: [BrickLink.PriceGuide.Key: BrickLink.PriceGuide.Data] = [:]
            for try await entry in group { if let (key, data) = entry { result[key] = data } }
            return result
        }
    }
}
