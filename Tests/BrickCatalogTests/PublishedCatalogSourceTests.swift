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

@Suite struct BundledCatalogSourceTests {
    func archive(in dir: URL, generated: Date) throws -> URL {
        var writer = CatalogWriter(generationDate: generated)
        writer.colors = [BrickLink.Color(id: 0, name: "(Not Applicable)", rgb: nil, type: [])]
        let raw = dir.appending(path: "raw-\(UUID())"), packed = dir.appending(path: "bundled-\(UUID()).xz")
        try writer.write(to: raw)
        try PublishedCatalogSource.compress(raw, to: packed)
        return packed
    }

    @Test func installsOnlyNewerCatalogs() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "BrickCatalogTests-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let local = dir.appending(path: BrickLink.Catalog.fileName)
        let old = BundledCatalogSource(archive: try archive(in: dir, generated: Date(timeIntervalSince1970: 1_000_000)))
        let new = BundledCatalogSource(archive: try archive(in: dir, generated: Date(timeIntervalSince1970: 2_000_000)))

        #expect(try await old.update(catalogAt: local, force: false, session: .shared) == .updated)
        #expect(try await old.update(catalogAt: local, force: false, session: .shared) == .notModified)
        #expect(try await new.update(catalogAt: local, force: false, session: .shared) == .updated)
        #expect(try BrickLink.Catalog(contentsOf: local).generationDate == Date(timeIntervalSince1970: 2_000_000))
        // A newer local catalog (e.g. downloaded) isn't replaced by an older bundled one.
        #expect(try await old.update(catalogAt: local, force: false, session: .shared) == .notModified)
        #expect(try await old.update(catalogAt: local, force: true, session: .shared) == .updated)
    }
}
