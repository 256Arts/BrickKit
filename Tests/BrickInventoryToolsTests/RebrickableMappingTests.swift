import BrickCore
@testable import BrickInventoryTools
import Testing

@Suite struct RebrickableMappingTests {
    private typealias Mapping = BrickLink.RebrickableMapping

    @Test func primaryExportNotImportAlias() {
        #expect(Mapping.partID("3001") == "3001")
        #expect(Mapping.partID("3001pr0001") == "3001pb100")
        // Rebrickable also imports 9148stk01 as 71935. Only 2942stk01 is an export ID.
        #expect(Mapping.partID("71935") == "2942stk01")
        #expect(Mapping.partID("nonexistent") == nil)
    }

    @Test func typesAndVariantNumbersAreSignificant() {
        #expect(Mapping.setID("6020-1") == "6020-1")
        #expect(Mapping.setID("71038-19") == "71038-2")
        #expect(Mapping.setID("71038-2") == "coldis100-2")
        #expect(Mapping.setID("fig-000001") == nil)
        #expect(Mapping.minifigID("fig-000001") == "twn381")
        #expect(Mapping.setID("ESSEN-1") == nil) // invalid BL placeholder "?"
    }

    @Test func colorNumbersAreNotInterchangeable() {
        #expect(Mapping.colorID(0) == 11)
        #expect(Mapping.colorID(4) == 5)
        #expect(Mapping.colorID(9999) == 0)
        #expect(Mapping.colorID(-1) == nil)
        #expect(Mapping.brickOwlColorID(38) == 11)
        #expect(Mapping.brickOwlColorID(81) == 5)
        #expect(Mapping.brickOwlColorID(9999) == nil)
    }

    @Test func bricksetUsesOnlyExplicitOrNonconflictingExactIDs() {
        #expect(Mapping.bricksetSetID("239-2") == "239")
        #expect(Mapping.bricksetSetID("6020-1") == "6020-1")
        #expect(Mapping.bricksetSetID("71038-19") == nil) // RB and BL disagree, no explicit BS mapping
        #expect(Mapping.bricksetSetID("1-4") == nil) // BL target of RB 01-1, no BS mapping
        #expect(Mapping.bricksetSetID("88019-1") == nil) // five possible RB variants
        #expect(Mapping.bricksetSetID("1562-2") == nil) // two possible RB variants
    }

    @Test func colorSpecificConflictDoesNotUseGenericBrickOwlItem() {
        let mappings = ["123": "P3001", "123-38": "", "123-81": "P3002"]
        #expect(Mapping.brickOwlItem("123", colorID: 38, in: mappings) == nil)
        #expect(Mapping.brickOwlItem("123", colorID: 81, in: mappings)?.id == "3002")
        #expect(Mapping.brickOwlItem("123", colorID: 39, in: mappings)?.id == "3001")
    }

    @Test func brickOwlUsesOnlyUniqueImportIDsAcrossTypes() throws {
        let brick = try #require(Mapping.brickOwlItem("771344", colorID: 81))
        #expect(brick.typeID == "P" && brick.id == "3001")
        #expect(Mapping.brickOwlItem("369479")?.typeID == "S")
        #expect(Mapping.brickOwlItem("260137")?.typeID == "M")
        #expect(Mapping.brickOwlItem("236047", colorID: 93)?.id == "4197pb011")
        #expect(Mapping.brickOwlItem("236047") == nil)
        #expect(Mapping.brickOwlItem("333459") == nil) // both a part and a set
        #expect(Mapping.brickOwlItem("771344-81") == nil)
    }
}
