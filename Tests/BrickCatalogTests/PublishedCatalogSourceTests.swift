import BrickCore
import Foundation
import Testing
@testable import BrickCatalog

@Suite struct PublishedCatalogSourceTests {
    @Test func compressedCatalogUnpacks() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "BrickCatalogTests-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var writer = CatalogWriter()
        writer.colors = [BrickLink.Color(id: 0, name: "(Not Applicable)", rgb: nil, type: [])]
        let original = dir.appending(path: "catalog"), packed = dir.appending(path: PublishedCatalogSource.assetName)
        let unpacked = dir.appending(path: "unpacked")
        try writer.write(to: original)
        try PublishedCatalogSource.compress(original, to: packed)
        try PublishedCatalogSource.decompress(from: packed, to: unpacked)
        #expect(try Data(contentsOf: unpacked) == Data(contentsOf: original))
        #expect(try BrickLink.Catalog(contentsOf: unpacked).colors.count == 1)

        try Data("not xz".utf8).write(to: packed)
        #expect(throws: (any Error).self) { try PublishedCatalogSource.decompress(from: packed, to: unpacked) }
    }

    @Test func assetURL() throws {
        let source = PublishedCatalogSource(baseURL: try #require(URL(string: "https://example.com/releases/latest/download")))
        #expect(source.remote.lastPathComponent == "catalog-v2.bkct.xz")
    }
}
