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

    @Test func rejectsRedirectsErrorsAndUnsupportedResponses() async throws {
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
        for invalid in ["<html>", "{}", "[1]", "{\"error\":\"Invalid key\"}"] {
            #expect(throws: BrickOwlClient.Failure.unsupportedResponse) { try BrickOwlTable.tables(in: Data(invalid.utf8)) }
        }
    }

    // Synthetic *model* columns. These are not a sample or assertion about Brick Owl's wire format.
    @Test func explicitMappingOnlyAndIndependentCopies() async throws {
        let table = BrickOwlTable(name: "", rows: [
            ["A": "771344-38", "B": "3", "C": "usedg", "D": "81", "E": "not copied"],
            ["A": "333459", "B": "1", "C": "other", "D": "", "E": "not copied"]
        ])
        var mapping = BrickOwlTable.Mapping()
        #expect(!mapping.isComplete)
        mapping.boid = "A"
        mapping.quantity = "A"
        #expect(!mapping.isComplete)
        mapping.quantity = "B"
        mapping.condition = "C"
        mapping.color = "D"
        let preview = try await table.preview(mapping, catalog: nil)
        #expect(preview.lots.map(\.quantity) == [3, 1])
        #expect(preview.lots.map(\.collectionCondition) == [.used, nil])
        #expect(preview.lots.allSatisfy { $0.isIncomplete && $0.comments.isEmpty && $0.remarks.isEmpty && $0.lotID == 0 })
        let chosen = try #require(preview.lots.first)
        #expect(chosen.itemID == "BOID:771344-38")
        #expect(chosen.colorName == "Brick Owl 81")
        var copy = try preview.localCopy(selected: [chosen.id], currencyCode: "CAD")
        #expect(copy.recordedPurpose == .collection)
        #expect(copy.lots.count == 1)
        #expect(copy.lots.first?.id != chosen.id)
        copy.lots[0].quantity = 4
        #expect(preview.lots.first?.quantity == 3)
        let reopened = try BrickLink.Inventory(bsx: copy.bsxData(changelogID: 0), catalog: nil)
        #expect(reopened.lots.first?.reference.raw.sourceCatalog == "Brick Owl")
        #expect(reopened.lots.first?.itemID == chosen.itemID)
        #expect(reopened.lots.first?.colorName == chosen.colorName)
        #expect(reopened.lots.first?.quantity == 4)
        #expect(throws: BrickOwlClient.Failure.invalidMapping) { try preview.localCopy(selected: [], currencyCode: "CAD") }
        #expect(throws: BrickOwlClient.Failure.invalidMapping) { try preview.localCopy(selected: [UUID()], currencyCode: "CAD") }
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
        let table = BrickOwlTable(name: "", rows: [
            ["A": "771344-38", "B": "1"], ["A": "771344", "B": "1", "C": "38"], ["A": "369479", "B": "1"],
            ["A": "771344-38", "B": "1", "C": "81"], ["A": "771344", "B": "1"], ["A": "333459", "B": "1"]
        ])
        var mapping = BrickOwlTable.Mapping()
        mapping.boid = "A"
        mapping.quantity = "B"
        mapping.color = "C"
        let preview = try await table.preview(mapping, catalog: catalog)
        #expect(preview.lots.prefix(3).map(\.itemID) == ["3001", "3001", "6020-1"])
        #expect(preview.lots.prefix(3).map(\.colorID) == [11, 11, 0])
        #expect(preview.lots.suffix(3).allSatisfy { $0.isIncomplete })
        #expect(preview.lots.allSatisfy { $0.collectionCondition == nil })
    }

    @Test func badRowRejectsWholePreview() async {
        let table = BrickOwlTable(name: "", rows: [["X": "123", "Y": "3"], ["X": "123", "Y": "-1"]])
        var mapping = BrickOwlTable.Mapping()
        mapping.boid = "X"
        mapping.quantity = "Y"
        await #expect(throws: BrickOwlClient.Failure.invalidRow(2)) { try await table.preview(mapping, catalog: nil) }
    }
}
