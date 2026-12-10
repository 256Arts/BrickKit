import BrickCore
import BrickInventoryTools
import Foundation
import Testing

@Suite struct ResolverTests {
    /// Parts 3001, 3062, 3069 (renamed from 3069b on day 2_460_500, changelog id 200), Tile (black-only) and a
    /// colorless set. Colors 0, 5 Red, 11 Black; color 12 merged into 11 (id 150); a 7 → 8 → 7 color cycle.
    static let catalog: BrickLink.Catalog = {
        var w = CatalogWriter(generationDate: Date(timeIntervalSince1970: 1_800_000_000))
        w.latestChangelogID = 300
        w.colors = [
            BrickLink.Color(id: 0, name: "(Not Applicable)", rgb: nil, type: []),
            BrickLink.Color(id: 5, name: "Red", rgb: nil, type: .solid),
            BrickLink.Color(id: 11, name: "Black", rgb: nil, type: .solid),
        ]
        w.categories = [BrickLink.Category(id: 1, name: "Misc")]
        w.itemTypes = [
            BrickLink.ItemType(code: UInt8(ascii: "P"), name: "Part", hasInventories: false, hasColors: true, hasWeight: true,
                               hasSubConditions: false, categoryIndexes: [0]),
            BrickLink.ItemType(code: UInt8(ascii: "S"), name: "Set", hasInventories: true, hasColors: false, hasWeight: true,
                               hasSubConditions: true, categoryIndexes: [0]),
        ]
        w.itemChangelog = [ // sorted by (from bytes, id)
            .init(id: 90, julianDay: 2_460_100, fromItemTypeAndID: "P3062", toItemTypeAndID: "P3062b"), // old & dangling
            .init(id: 200, julianDay: 2_460_500, fromItemTypeAndID: "P3069b", toItemTypeAndID: "P3069"),
            .init(id: 210, julianDay: 2_460_510, fromItemTypeAndID: "Pa", toItemTypeAndID: "Pb"),
            .init(id: 220, julianDay: 2_460_520, fromItemTypeAndID: "Pb", toItemTypeAndID: "Pa"), // a → b → a cycle
        ]
        w.colorChangelog = [
            .init(id: 150, julianDay: 2_460_300, fromColorID: 12, toColorID: 11),
            .init(id: 160, julianDay: 2_460_310, fromColorID: 7, toColorID: 8),
            .init(id: 170, julianDay: 2_460_320, fromColorID: 8, toColorID: 7),
        ]
        for (id, name) in [("3001", "Brick 2 x 4"), ("3062", "Brick Round 1 x 1"), ("3069", "Tile 1 x 2"), ("Pa", "Thing")] {
            try! w.append(BrickLink.CatalogItem(id: id, name: name, itemTypeIndex: 0, categoryIndexes: [0], knownColorIndexes: [1, 2]))
        }
        try! w.append(BrickLink.CatalogItem(id: "6020-1", name: "Magic Shop", itemTypeIndex: 1, categoryIndexes: [0]))
        let url = FileManager.default.temporaryDirectory.appending(path: "ResolverTests-\(UUID()).bkct")
        try! w.write(to: url)
        return try! BrickLink.Catalog(contentsOf: url)
    }()

    func lot(_ type: Character? = "P", _ id: String, color: UInt32 = 5, itemName: String = "", colorName: String = "") -> BrickLink.Lot {
        var raw = BrickLink.Incomplete()
        raw.itemTypeID = type
        raw.itemID = id
        raw.colorID = color
        raw.itemName = itemName
        raw.colorName = colorName
        var lot = BrickLink.Lot()
        lot.incomplete = raw
        return lot
    }

    @Test func storedReferencesResolveDirectly() {
        var l = lot("P", "3001")
        #expect(Self.catalog.resolve(&l) == .direct)
        #expect(l.item?.id == "3001" && l.color?.id == 5 && l.incomplete == nil)
    }

    @Test func followsEntriesNewerThanTheChangelogID() {
        var l = lot("P", "3069b", color: 12)
        #expect(Self.catalog.resolve(&l, changelogID: 100) == .changelog)
        #expect(l.item?.id == "3069" && l.color?.id == 11)
    }

    @Test func existingIDsIgnoreEntriesTheDocumentAlreadySaw() {
        // 3062 → 3062b (id 90) predates the document; 3062 still exists.
        var l = lot("P", "3062")
        #expect(Self.catalog.resolve(&l, changelogID: 100) == .direct)
        #expect(l.item?.id == "3062")
        // Without a cutoff the dangling entry is followed, but leads nowhere: keep the stored id.
        var old = lot("P", "3062")
        #expect(Self.catalog.resolve(&old, changelogID: 10) == .direct)
        #expect(old.item?.id == "3062")
    }

    @Test func creationDateIsTheCutoffWithoutAnID() {
        let before = julianDayToDate(2_460_400), after = julianDayToDate(2_460_600)
        var a = lot("P", "3069b")
        #expect(Self.catalog.resolve(&a, creationDate: before) == .changelog)
        #expect(a.item?.id == "3069")
        // An id that no longer exists still trusts the changelog, however old the entry.
        var b = lot("P", "3069b")
        #expect(Self.catalog.resolve(&b, creationDate: after) == .changelog)
        #expect(b.item?.id == "3069")
        var c = lot("P", "3069b")
        #expect(Self.catalog.resolve(&c) == .changelog)
    }

    @Test func cyclesEnd() {
        var item = lot("P", "Pa")
        #expect(Self.catalog.resolve(&item, changelogID: 1) == .direct) // a → b → a
        #expect(item.item?.id == "Pa")
        var color = lot("P", "3001", color: 7)
        #expect(Self.catalog.resolve(&color, changelogID: 1) == .failed)
        #expect(color.item?.id == "3001" && color.color == nil)
    }

    @Test func fallsBackToNamesThenCaseInsensitiveIDs() {
        var named = lot("P", "nope", itemName: "tile 1 x 2", colorName: "black")
        named.incomplete?.colorID = BrickLink.Color.invalidID
        #expect(Self.catalog.resolve(&named) == .changelog)
        #expect(named.item?.id == "3069" && named.color?.id == 11)

        var cased = lot("P", "pA")
        #expect(Self.catalog.resolve(&cased) == .changelog)
        #expect(cased.item?.id == "Pa")
    }

    @Test func eachSideFailsOnItsOwn() {
        var badItem = lot("P", "nope-xyz")
        #expect(Self.catalog.resolve(&badItem) == .failed)
        #expect(badItem.item == nil && badItem.color?.id == 5)
        #expect(badItem.incomplete?.itemID == "nope-xyz" && badItem.itemID == "nope-xyz")

        var badColor = lot("P", "3001", color: 999)
        #expect(Self.catalog.resolve(&badColor) == .failed)
        #expect(badColor.item?.id == "3001" && badColor.color == nil && badColor.incomplete?.colorID == 999)

        let resolution = Self.catalog.resolution(of: badColor.incomplete!)
        #expect(resolution.item != nil && !resolution.itemFixed && resolution.color == nil)
    }

    @Test func colorlessItemsNeedNoColor() {
        var set = lot("S", "6020-1", color: BrickLink.Color.invalidID)
        #expect(Self.catalog.resolve(&set) == .direct)
        #expect(set.color?.id == 0)
        var part = lot("P", "3001", color: BrickLink.Color.invalidID)
        #expect(Self.catalog.resolve(&part) == .failed)
    }
}
