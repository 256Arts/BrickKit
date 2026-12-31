import BrickCore
import Foundation
import Testing
@testable import BrickCatalogBuilder

/// Made-up mappings in Rebrickable's layout.
@Suite struct LDrawPartMapTests {
    static let mappings = [
        "1000,BL,1000,True,True", "1000,LD,1000,True,True",                                      // one to one
        "2000c,BL,2000a,True,True", "2000c,LD,2000A.dat,True,True",                              // numbers that mislead
        "3000a,BL,3000,True,True", "3000b,BL,3000,True,False",                                   // aliases
        "3000a,LD,3000a,True,True", "3000b,LD,3000b,True,True", "3000a,LD,3000,False,True", "3000b,LD,3000,True,False",
        "4000pr1,BL,4000pb1,True,True", "4000pr2,BL,4000pb2,True,True",                          // conflict
        "4000pr1,LD,4000p1,True,True", "4000pr2,LD,4000p1,True,False",
        "5000,LD,5000,True,True",                                                                // no BrickLink id
        "6000x,BL,6000,True,True", "6000x,LD,6000,False,True", "6000,LD,6000,True,False",        // same id, different source
        "7000,BL,7000,True,True", "7000,BL,7001,False,True", "7000,LD,7000,True,True",           // alternate BrickLink id
        "1000,LD,n/a,True,True", "8000,BO,8000,True,True",                                       // placeholder, no LDraw id
    ]

    func build(_ mappings: [String] = Self.mappings, ldraw: Bool = true) throws -> (CatalogWriter, CatalogBuilder.Report) {
        let dir = try CatalogBuilderTests().downloads()
        defer { try? FileManager.default.removeItem(at: dir) }
        let parts = ["1000", "2000a", "2000c", "3000a", "3000b", "4000pr1", "4000pr2", "5000", "6000", "6000x", "7000", "8000"]
        try ("part_num,name,part_cat_id,part_material\n" + parts.map { "\($0),Part \($0),1,Plastic\n" }.joined())
            .write(to: dir.appending(path: "parts.csv"), atomically: true, encoding: .utf8)
        try ("part_num,ext_system,ext_id,is_export_id,is_import_id\n" + mappings.map { $0 + "\n" }.joined())
            .write(to: dir.appending(path: "part_mappings.csv"), atomically: true, encoding: .utf8)
        return try CatalogBuilder(directory: dir, generationDate: Date(timeIntervalSince1970: 0), includesLDrawParts: ldraw).build()
    }

    func open(_ data: Data) throws -> BrickLink.Catalog {
        let url = FileManager.default.temporaryDirectory.appending(path: "LDrawPartMapTests-\(UUID()).bkct")
        defer { try? FileManager.default.removeItem(at: url) } // stays mapped
        try data.write(to: url)
        return try BrickLink.Catalog(contentsOf: url)
    }

    @Test func mapsOnlyWhatTheMappingsSay() throws {
        let (writer, report) = try build()
        let catalog = try open(writer.data())
        let map = try #require(try catalog.ldrawPartMap())
        #expect(map == writer.ldrawPartMap && map.attribution == CatalogBuilder.attribution && map.sourceSHA256.count == 64)
        #expect(report.ldrawParts == [.brickLink: 6, .rebrickableOnly: 1, .ambiguous: 2] && report.skippedLDrawMappings == 1)

        #expect(map.entry(for: "1000")?.brickLinkID == "1000")
        #expect(map.entry(for: "2000a")?.candidates.map(\.rebrickableID) == ["2000c"])
        #expect(map.entry(for: "2000c") == nil)
        #expect(map.entry(for: "7000")?.brickLinkID == "7000" && map.entry(for: "7001") == nil)
        // In the catalog, but nothing says which LDraw part it is.
        #expect(catalog.item(typeID: "P", id: "8000") != nil && map.entry(for: "8000") == nil)
        #expect(map.entry(for: "n/a") == nil)
    }

    @Test func aliasesLeadToOnePart() throws {
        let map = try #require(try build().0.ldrawPartMap)
        for id in ["3000", "3000a", "3000b"] { #expect(map.entry(for: id)?.brickLinkID == "3000") }
        #expect(map.entry(for: "3000")?.candidates.map(\.flags) == [[.ldrawImport, .brickLinkImport], .ldrawExport])
    }

    @Test func conflictsStayAmbiguous() throws {
        let map = try #require(try build().0.ldrawPartMap)
        let printed = try #require(map.entry(for: "4000p1"))
        #expect(printed.status == .ambiguous && printed.partID == nil && printed.brickLinkID == nil)
        #expect(printed.candidates.map(\.partID) == ["4000pb1", "4000pb2"])
        #expect(printed.defaultCandidate?.partID == "4000pb1")
        // BrickLink's 6000 and Rebrickable's 6000 are different parts.
        let sameID = try #require(map.entry(for: "6000"))
        #expect(sameID.status == .ambiguous && sameID.candidates.map(\.idSource) == [.rebrickable, .brickLink])
        #expect(sameID.candidates.allSatisfy { $0.partID == "6000" && $0.flags.contains(.mixedItem) })
        // Two BrickLink exports for one part.
        let two = try #require(try build(["1000,BL,a,True,True", "1000,BL,b,True,True", "1000,LD,1000,True,True"]).0.ldrawPartMap)
        #expect(two.entry(for: "1000")?.status == .ambiguous)
    }

    @Test func rebrickableIDsAreNotBrickLinkIDs() throws {
        let entry = try #require(try build().0.ldrawPartMap?.entry(for: "5000"))
        #expect(entry.status == .rebrickableOnly && entry.brickLinkID == nil && entry.partID == "5000")
    }

    @Test func rowOrderDoesNotMatter() throws {
        let a = try #require(try build().0.ldrawPartMap), b = try #require(try build(Self.mappings.reversed()).0.ldrawPartMap)
        #expect(a.entries == b.entries)
        #expect(try build().0.data() == build().0.data())
    }

    @Test(arguments: [("3001", "3001"), (" 3001.DAT\n", "3001"), ("parts\\3001P01.dat", "3001p01"), ("Parts/3001-f1.dat", "3001-f1"),
                      ("s\\3001s01.dat", nil), ("n/a", nil), ("", nil), (".dat", nil)] as [(String, String?)])
    func normalizes(name: String, id: String?) {
        #expect(BrickLink.LDrawPartMap.normalizedID(name) == id)
    }

    @Test func isOptionalAndAdditive() throws {
        let plain = try build(ldraw: false).0.data(), mapped = try build().0.data()
        let old = try open(plain), new = try open(mapped)
        #expect(try old.ldrawPartMap() == nil)
        #expect(old.items.map(\.id) == new.items.map(\.id) && old.items.map(\.name) == new.items.map(\.name) && old.colors == new.colors)
        // A reader that doesn't know the section sees an unknown tag.
        var unknown = mapped
        unknown.replaceSubrange(try #require(unknown.range(of: Data("LDPT".utf8))), with: Data("XXXX".utf8))
        #expect(try open(unknown).items.count == old.items.count && open(unknown).ldrawPartMap() == nil)
    }

    @Test func damageOnlyAffectsTheMap() throws {
        let data = try build().0.data()
        let entry = data.range(of: Data(CatalogBuilder.attribution.utf8)).map { $0.lowerBound - 8 }
        let start = try #require(entry)
        var newer = data
        newer[start] = 99
        #expect(try open(newer).ldrawPartMap() == nil)
        var corrupt = data
        corrupt[start + 7] = 0xff // the attribution's length
        let catalog = try open(corrupt)
        #expect(catalog.item(typeID: "P", id: "1000") != nil)
        #expect(throws: BrickLink.CatalogError.self) { try catalog.ldrawPartMap() }
    }
}
