import BrickCore
import Foundation
import Testing
@testable import BrickCatalogBuilder

/// Tiny synthetic downloads in Rebrickable's layout (not real catalog data).
@Suite struct CatalogBuilderTests {
    func downloads() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "BrickCatalogBuilderTests-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let files = [
            "colors": "id,name,rgb,is_trans,num_parts,num_sets,y1,y2\n-1,[Unknown],0033B2,False,1,1,2000,2000\n0,Black,05131D,False,1,1,1957,2027\n4,Red,C91A09,False,1,1,1949,2027\n",
            "color_mappings": "id,ext_system,ext_id,ext_descr,is_export_id,is_import_id\n0,BL,11,\"[\"\"Black\"\"]\",True,True\n0,LD,256,\"[\"\"Rubber_Black\"\"]\",False,True\n0,LD,0,\"[\"\"Black\"\"]\",True,True\n4,BL,5,\"[\"\"Red\"\"]\",True,True\n4,LD,4,\"[\"\"Red\"\"]\",False,True\n",
            "part_categories": "id,name\n1,Bricks\n",
            "parts": "part_num,name,part_cat_id,part_material\n3001,\"Brick 2 x 4\",1,Plastic\n3001pr0001,\"Brick 2 x 4, printed\",1,Plastic\n",
            "part_mappings": "part_num,ext_system,ext_id,is_export_id,is_import_id\n3001pr0001,BL,3001pb001,True,True\n3001,BO,99,True,True\n",
            "themes": "id,name,parent_id\n7,Castle,\n",
            "sets": "set_num,name,year,theme_id,num_parts,img_url\n6020-1,Magic Shop,1993,7,3,x\n",
            "set_mappings": "set_num,ext_system,ext_id\nfig-000001,BL,sw0001\n",
            "minifigs": "fig_num,name,num_parts,img_url\nfig-000001,Wizard,1,x\n",
            "elements": "element_id,part_num,color_id,design_id\n300121,3001,4,\n300126,3001,0,\n",
            "inventories": "id,version,set_num\n1,1,6020-1\n2,2,6020-1\n3,1,fig-000001\n",
            "inventory_parts": "inventory_id,part_num,color_id,quantity,is_spare,img_url\n1,3001,4,9,False,\n2,3001,4,2,False,\n2,3001,0,1,True,\n3,3001pr0001,4,1,False,\n",
            "inventory_sets": "inventory_id,set_num,quantity\n",
            "inventory_minifigs": "inventory_id,fig_num,quantity\n2,fig-000001,1\n",
        ]
        for (name, text) in files { try text.write(to: dir.appending(path: "\(name).csv"), atomically: true, encoding: .utf8) }
        return dir
    }

    @Test func buildsAnOpenableBrickLinkKeyedCatalog() throws {
        let dir = try downloads()
        let (writer, report) = try CatalogBuilder(directory: dir).build()
        let url = dir.appending(path: BrickLink.Catalog.fileName)
        try writer.write(to: url)
        let catalog = try BrickLink.Catalog(contentsOf: url)
        #expect(report.itemCounts == ["P": 2, "S": 1, "M": 1] && report.pccs == 2 && report.droppedColors == ["[Unknown]"])

        // Rebrickable color 0 (Black) is BrickLink 11; 4 (Red) is 5.
        #expect(catalog.color(id: 11)?.name == "Black" && catalog.color(id: 5)?.ldrawID == 4)
        // Of several LDraw ids the export one wins, not the first (256); a lone import id still counts (Red).
        #expect(catalog.color(id: 11)?.ldrawID == 0)
        let brick = try #require(catalog.item(typeID: "P", id: "3001"))
        #expect(brick.name == "Brick 2 x 4" && brick.category?.name == "Bricks")
        #expect(brick.color(forPCC: 300126)?.id == 11 && brick.knownColors.map(\.id) == [5, 11])
        // Only the newest inventory counts; spares aren't "appears in".
        #expect(brick.appearsIn().count == 1 && brick.appearsIn().first?.entries.first?.quantity == 2)
        #expect(brick.yearReleased == 1993)
        // Mapped ids replace Rebrickable's.
        #expect(catalog.item(typeID: "P", id: "3001pb001") != nil && catalog.item(typeID: "P", id: "3001pr0001") == nil)
        #expect(catalog.item(typeID: "M", id: "sw0001")?.name == "Wizard")

        let set = try #require(catalog.item(typeID: "S", id: "6020-1"))
        #expect(set.category?.name == "Castle" && set.consistsOf.count == 3)
        #expect(set.consistsOf.contains { $0.isExtra && $0.quantity == 1 })
    }

    @Test func requiresTheDownloads() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "BrickCatalogBuilderTests-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        #expect(throws: CatalogBuilder.BuildError.self) { try CatalogBuilder(directory: dir).build() }
    }
}
