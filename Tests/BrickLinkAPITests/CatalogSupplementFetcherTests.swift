import BrickCore
import Foundation
import Testing
@testable import BrickLinkAPI

@Suite struct CatalogSupplementFetcherTests {
    @Test func decodesNameEntities() {
        #expect(BrickLink.unescapingHTML("Brick 2 x 4 &#40;Old&#41; &amp; &quot;New&quot;") == "Brick 2 x 4 (Old) & \"New\"")
        #expect(BrickLink.unescapingHTML("Tom &#x26; Jerry &bogus; &") == "Tom & Jerry &bogus; &")
        #expect(BrickLink.unescapingHTML("plain") == "plain")
    }

    @Test func mapsSubsetsToParts() throws {
        let json = """
        {"match_no":1,"entries":[
          {"item":{"no":"3001","type":"PART","name":"Brick"},"color_id":5,"quantity":2,"extra_quantity":1,"is_alternate":false,"is_counterpart":false},
          {"item":{"no":"3001b","type":"PART"},"color_id":5,"quantity":2,"extra_quantity":0,"is_alternate":true,"is_counterpart":false}]}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let group = try decoder.decode(SubsetEntry.self, from: Data(json.utf8))
        let parts = CatalogSupplementFetcher.parts([group])
        #expect(parts.map(\.id) == ["3001", "3001", "3001b"])
        #expect(parts.map(\.quantity) == [2, 1, 2])
        #expect(parts.map(\.isExtra) == [false, true, false] && parts.map(\.isAlternate) == [false, false, true])
        #expect(parts.allSatisfy { $0.matchNo == 1 && $0.typeID == "P" })
    }
}
