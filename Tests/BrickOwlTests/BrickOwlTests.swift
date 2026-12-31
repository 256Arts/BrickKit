import BrickCore
import BrickInventoryTools
import Foundation
import Testing
@testable import BrickOwl

@Suite struct BrickOwlTests {
    @Test func readOnlyTransport() throws {
        let request = try BrickOwlClient.request(key: "test-token")
        #expect(request.url?.absoluteString == "https://api.brickowl.com/v1/collection/lots")
        #expect(request.httpMethod == "GET")
        #expect(request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token")
        #expect(request.value(forHTTPHeaderField: "User-Agent")?.contains("BrickOwlCollection") == true)
        #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-store")
        let configuration = BrickOwlClient.configuration()
        #expect(configuration.urlCache == nil)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.httpCookieStorage == nil)
        #expect(throws: BrickOwlClient.Failure.accessDenied) { try BrickOwlClient.request(key: "a\r\nb") }
    }

    @Test func rejectsRedirectsAndHTTPFailures() async throws {
        let endpoint = BrickOwlClient.endpoint
        let other = try #require(URL(string: "https://example.org/"))
        let session = URLSession(configuration: BrickOwlClient.configuration())
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: endpoint)
        let redirect = try #require(HTTPURLResponse(url: endpoint, statusCode: 302, httpVersion: nil, headerFields: nil))
        let next = await BrickOwlClient.NoRedirects().urlSession(session, task: task, willPerformHTTPRedirection: redirect,
                                                                newRequest: URLRequest(url: other))
        #expect(next == nil)
        let failures: [Int: BrickOwlClient.Failure] = [302: .unavailable, 401: .accessDenied, 403: .accessDenied,
                                                       429: .throttled, 503: .unavailable]
        for (status, expected) in failures {
            let response = try #require(HTTPURLResponse(url: endpoint, statusCode: status, httpVersion: nil, headerFields: nil))
            #expect(throws: expected) { try BrickOwlClient.validate(response) }
        }
        let foreign = try #require(HTTPURLResponse(url: other, statusCode: 200, httpVersion: nil, headerFields: nil))
        #expect(throws: BrickOwlClient.Failure.unavailable) { try BrickOwlClient.validate(foreign) }
    }

    @Test(arguments: ["<html>", "{}", "null", #"{"error":"Invalid key"}"#])
    func rejectsMalformedRoot(_ json: String) {
        #expect(throws: BrickOwlClient.Failure.unsupportedResponse) {
            try BrickOwlCollection.decode(Data(json.utf8))
        }
    }

    @Test(arguments: ["1", #"{"boid":"123"}"#, #"{"boid":"123-","qty":"1"}"#,
                      #"{"boid":"123","qty":1}"#, #"{"boid":"123","qty":"-1"}"#])
    func rejectsWholeCollectionWhenARowIsMalformed(_ row: String) {
        let json = #"[{"boid":"123","qty":"3"},\#(row)]"#
        #expect(throws: BrickOwlClient.Failure.invalidRow(2)) {
            try BrickOwlCollection.decode(Data(json.utf8))
        }
    }

    @Test func acceptsEmptyCollection() async throws {
        let collection = try BrickOwlCollection.decode(Data("[]".utf8))
        #expect(collection.count == 0)
        let preview = try await collection.preview(catalog: nil)
        #expect(preview.lots.isEmpty)
        #expect(preview.possibleDuplicates == 0)
    }

    @Test func decodesConditionsAndMakesIndependentCopies() async throws {
        let json = """
        [
            {"boid":"123456-81","qty":"3","con":"new","full_con":"news"},
            {"boid":"234567","qty":"1","con":"new","full_con":"new"},
            {"boid":"345678","qty":"2","con":"used"},
            {"boid":"456789","qty":"4","con":"other"}
        ]
        """
        let collection = try BrickOwlCollection.decode(Data(json.utf8))
        #expect(collection.count == 4)
        let preview = try await collection.preview(catalog: nil)
        #expect(preview.lots.map(\.quantity) == [3, 1, 2, 4])
        #expect(preview.lots.map(\.collectionCondition) == [.new, .new, .used, nil])
        #expect(preview.lots.map(\.subCondition) == [.sealed, .none, .none, .none])
        #expect(preview.lots.allSatisfy { $0.isIncomplete })
        let chosen = try #require(preview.lots.first)
        #expect(chosen.itemID == "BOID:123456-81")
        #expect(chosen.colorName == "Brick Owl 81")
        var copy = try preview.localCopy(selected: [chosen.id], currencyCode: "CAD")
        #expect(copy.recordedPurpose == .collection)
        try #require(copy.lots.count == 1)
        #expect(copy.lots[0].id != chosen.id)
        copy.lots[0].quantity = 4
        #expect(preview.lots.first?.quantity == 3)
        let reopened = try BrickLink.Inventory(bsx: copy.bsxData(changelogID: 0), catalog: nil)
        #expect(reopened.lots.first?.reference.raw.sourceCatalog == "Brick Owl")
        #expect(reopened.lots.first?.itemID == chosen.itemID)
        #expect(reopened.lots.first?.colorName == chosen.colorName)
        #expect(reopened.lots.first?.quantity == 4)
        #expect(throws: BrickOwlClient.Failure.invalidSelection) { try preview.localCopy(selected: [], currencyCode: "CAD") }
        #expect(throws: BrickOwlClient.Failure.invalidSelection) { try preview.localCopy(selected: [UUID()], currencyCode: "CAD") }
    }

    @Test func ignoresPrivateFieldsAndUnverifiedType() async throws {
        let json = """
        [{"boid":"123456","qty":"3","con":"new","ids":{"other":"synthetic-id"},
          "lot_id":"987654","note":"synthetic private note","price":"42.75","type":"P"}]
        """
        let minimalJSON = #"[{"boid":"123456","qty":"3","con":"new"}]"#
        let collection = try BrickOwlCollection.decode(Data(json.utf8))
        let minimal = try BrickOwlCollection.decode(Data(minimalJSON.utf8))
        let preview = try await collection.preview(catalog: nil)
        let minimalPreview = try await minimal.preview(catalog: nil)
        let lot = try #require(preview.lots.first)
        #expect(preview.lots.map(\.content) == minimalPreview.lots.map(\.content))
        #expect(lot.lotID == 0)
        #expect(lot.price == 0)
        #expect(lot.comments.isEmpty && lot.remarks.isEmpty)
        #expect(lot.itemTypeID == nil)
        let copy = try preview.localCopy(selected: [lot.id], currencyCode: "CAD")
        let bsx = String(decoding: copy.bsxData(changelogID: 0), as: UTF8.self)
        for ignored in ["synthetic-id", "987654", "synthetic private note", "42.75"] {
            #expect(!bsx.contains(ignored))
        }
    }

    @Test func resolvesOnlyVerifiedItemAndColorPairs() async throws {
        var writer = CatalogWriter()
        writer.colors = [.init(id: 0, name: "None", rgb: nil, type: []), .init(id: 11, name: "Black", rgb: nil, type: .solid)]
        writer.categories = [.init(id: 1, name: "Misc")]
        writer.itemTypes = [
            .init(code: UInt8(ascii: "P"), name: "Part", hasInventories: false, hasColors: true, hasWeight: true,
                  hasSubConditions: false, categoryIndexes: [0]),
            .init(code: UInt8(ascii: "S"), name: "Set", hasInventories: true, hasColors: false, hasWeight: true,
                  hasSubConditions: true, categoryIndexes: [0])
        ]
        try writer.append(.init(id: "3001", name: "Brick", itemTypeIndex: 0, categoryIndexes: [0], knownColorIndexes: [1]))
        try writer.append(.init(id: "6020-1", name: "Set", itemTypeIndex: 1, categoryIndexes: [0]))
        let scratch = URL.cachesDirectory.appending(path: "agent-scratch/BrickKit")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let file = scratch.appending(path: "OwlTest-\(UUID()).bkct")
        try writer.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let catalog = try BrickLink.Catalog(contentsOf: file)
        let json = """
        [
            {"boid":"771344-38","qty":"1"},
            {"boid":"369479","qty":"1"},
            {"boid":"771344-81","qty":"1"},
            {"boid":"771344","qty":"1"},
            {"boid":"333459","qty":"1"}
        ]
        """
        let collection = try BrickOwlCollection.decode(Data(json.utf8))
        let preview = try await collection.preview(catalog: catalog)
        #expect(preview.lots.prefix(2).map(\.itemID) == ["3001", "6020-1"])
        #expect(preview.lots.prefix(2).map(\.colorID) == [11, 0])
        #expect(preview.lots.suffix(3).allSatisfy { $0.isIncomplete })
        #expect(preview.lots.allSatisfy { $0.collectionCondition == nil })
    }
}
