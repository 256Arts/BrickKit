import BrickCore
import Foundation
import Testing

@Suite struct ReferenceResolutionTests {
    /// Parts 3001, 3062, 3069 (renamed from 3069b on day 2_460_500, changelog id 200), renumbering chains
    /// 7 → 7b, 8 → 8a then 8 → 8b, 9a → 9b → 9c (two parts named "Twin"), Tile (black-only) and a colorless set. Colors 0, 5 Red, 11 Black; color 12 merged into 11 (id 150); a 7 → 8 → 7 color cycle.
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
            .init(id: 270, julianDay: 2_460_570, fromItemTypeAndID: "P7", toItemTypeAndID: "P7b"),
            .init(id: 100, julianDay: 2_460_200, fromItemTypeAndID: "P7b", toItemTypeAndID: "P7c"), // predates 7 → 7b
            .init(id: 240, julianDay: 2_460_540, fromItemTypeAndID: "P8", toItemTypeAndID: "P8a"),
            .init(id: 260, julianDay: 2_460_560, fromItemTypeAndID: "P8", toItemTypeAndID: "P8b"), // 8 reused, then renamed again
            .init(id: 230, julianDay: 2_460_530, fromItemTypeAndID: "P9a", toItemTypeAndID: "P9b"),
            .init(id: 250, julianDay: 2_460_550, fromItemTypeAndID: "P9b", toItemTypeAndID: "P9c"),
            .init(id: 210, julianDay: 2_460_510, fromItemTypeAndID: "Pa", toItemTypeAndID: "Pb"),
            .init(id: 220, julianDay: 2_460_520, fromItemTypeAndID: "Pb", toItemTypeAndID: "Pa"), // a → b → a cycle
        ]
        w.colorChangelog = [
            .init(id: 150, julianDay: 2_460_300, fromColorID: 12, toColorID: 11),
            .init(id: 160, julianDay: 2_460_310, fromColorID: 7, toColorID: 8),
            .init(id: 170, julianDay: 2_460_320, fromColorID: 8, toColorID: 7),
        ]
        for (id, name) in [("3001", "Brick 2 x 4"), ("3062", "Brick Round 1 x 1"), ("3069", "Tile 1 x 2"), ("7b", "Seven"), ("7c", "Seven C"),
                         ("8a", "Twin"), ("8b", "Twin"), ("9c", "Nine"), ("Pa", "Thing")] {
            try! w.append(BrickLink.CatalogItem(id: id, name: name, itemTypeIndex: 0, categoryIndexes: [0], knownColorIndexes: [1, 2]))
        }
        try! w.append(BrickLink.CatalogItem(id: "6020-1", name: "Magic Shop", itemTypeIndex: 1, categoryIndexes: [0]))
        let url = FileManager.default.temporaryDirectory.appending(path: "ResolverTests-\(UUID()).bkct")
        try! w.write(to: url)
        return try! BrickLink.Catalog(contentsOf: url)
    }()

    func raw(_ type: Character? = "P", _ id: String, color: UInt32 = 5, itemName: String = "", colorName: String = "") -> BrickLink.RawReference {
        var raw = BrickLink.RawReference()
        raw.itemTypeID = type
        raw.itemID = id
        raw.colorID = color
        raw.itemName = itemName
        raw.colorName = colorName
        return raw
    }

    func outcome(_ raw: BrickLink.RawReference, _ snapshot: BrickLink.ChangelogSnapshot = .unknown,
                 allowsAnyColor: Bool = false) -> (BrickLink.Reference, BrickLink.ResolveResult) {
        let resolution = Self.catalog.resolution(of: raw, asOf: snapshot, allowsAnyColor: allowsAnyColor)
        #expect(Self.catalog.resolve(raw, asOf: snapshot, allowsAnyColor: allowsAnyColor) == resolution.reference(keeping: raw))
        return (resolution.reference(keeping: raw), resolution.result)
    }

    @Test func storedReferencesResolveDirectly() {
        let (reference, result) = outcome(raw("P", "3001"))
        #expect(result == .direct)
        #expect(reference.item?.id == "3001" && reference.color?.id == 5)
    }

    @Test func followsEntriesNewerThanTheChangelogID() {
        let (reference, result) = outcome(raw("P", "3069b", color: 12), .changelogID(100))
        #expect(result == .changelog)
        #expect(reference.item?.id == "3069" && reference.color?.id == 11)
    }

    @Test func existingIDsIgnoreEntriesTheWriterAlreadySaw() {
        // 3062 → 3062b (id 90) predates the snapshot; 3062 still exists.
        var (reference, result) = outcome(raw("P", "3062"), .changelogID(100))
        #expect(result == .direct && reference.item?.id == "3062")
        // Without a cutoff the dangling entry is followed, but leads nowhere: keep the stored id.
        (reference, result) = outcome(raw("P", "3062"), .changelogID(10))
        #expect(result == .direct && reference.item?.id == "3062")
    }

    @Test func dateIsTheCutoffWithoutAnID() {
        let before = julianDayToDate(2_460_400), after = julianDayToDate(2_460_600)
        // An id that no longer exists still trusts the changelog, however old the entry.
        for snapshot in [BrickLink.ChangelogSnapshot.date(before), .date(after), .unknown] {
            let (reference, result) = outcome(raw("P", "3069b"), snapshot)
            #expect(result == .changelog && reference.item?.id == "3069")
        }
        #expect(BrickLink.ChangelogSnapshot(changelogID: 5, date: before) == .changelogID(5))
        #expect(BrickLink.ChangelogSnapshot(date: before) == .date(before))
        #expect(BrickLink.ChangelogSnapshot() == .unknown)
    }

    @Test func cyclesEnd() {
        let (item, itemResult) = outcome(raw("P", "Pa"), .changelogID(1)) // a → b → a
        #expect(itemResult == .direct && item.item?.id == "Pa")
        let (color, colorResult) = outcome(raw("P", "3001", color: 7), .changelogID(1))
        #expect(colorResult == .failed && !color.isResolved)
    }

    @Test func fallsBackToNamesThenCaseInsensitiveIDs() {
        let (named, namedResult) = outcome(raw("P", "nope", color: BrickLink.Color.invalidID, itemName: "tile 1 x 2", colorName: "black"))
        #expect(namedResult == .changelog && named.item?.id == "3069" && named.color?.id == 11)
        let (cased, casedResult) = outcome(raw("P", "pA"))
        #expect(casedResult == .changelog && cased.item?.id == "Pa")
    }

    @Test func eachSideFailsOnItsOwnAndTheLotKeepsTheRawValues() {
        let badItem = raw("P", "nope-xyz")
        let (reference, result) = outcome(badItem)
        #expect(result == .failed && reference == .unresolved(badItem) && reference.raw.itemID == "nope-xyz")

        let badColor = raw("P", "3001", color: 999)
        #expect(outcome(badColor).1 == .failed)
        #expect(outcome(badColor).0 == .unresolved(badColor) && outcome(badColor).0.raw.colorID == 999)
        let resolution = Self.catalog.resolution(of: badColor)
        #expect(resolution.item != nil && !resolution.itemWasCorrected && resolution.color == nil)
    }

    @Test func colorlessItemsNeedNoColor() {
        let (set, setResult) = outcome(raw("S", "6020-1", color: BrickLink.Color.invalidID))
        #expect(setResult == .direct && set.color?.id == 0)
        #expect(outcome(raw("P", "3001", color: BrickLink.Color.invalidID)).1 == .failed)
    }

    @Test func wantedListsMayLeaveTheColorOpen() {
        for open in [BrickLink.Color.invalidID, 0] {
            let (part, result) = outcome(raw("P", "3001", color: open), allowsAnyColor: true)
            #expect(result == .direct && part.colorChoice == .any && part.color == nil && part.isResolved)
        }
        // Not asked for, an unspecified color on a colored part still fails; a named one is never "any".
        #expect(outcome(raw("P", "3001", color: BrickLink.Color.invalidID)).1 == .failed)
        #expect(outcome(raw("P", "3001", color: 11), allowsAnyColor: true).0.colorChoice == .color(Self.catalog.color(id: 11)!))
        #expect(outcome(raw("P", "3001", color: BrickLink.Color.invalidID, colorName: "nope"), allowsAnyColor: true).1 == .failed)
        // Colorless item types never become "any".
        #expect(outcome(raw("S", "6020-1", color: BrickLink.Color.invalidID), allowsAnyColor: true).0.color?.id == 0)
    }

    @Test func resolvedReferencesStateTheirRawValues() throws {
        let item = try #require(Self.catalog.item(typeID: "P", id: "3001"))
        let any = BrickLink.Reference.resolved(item, .any).raw
        #expect(any.itemID == "3001" && any.itemTypeID == "P" && any.itemName == "Brick 2 x 4" && !any.namesColor)
        let red = BrickLink.Reference.resolved(item, .color(Self.catalog.color(id: 5)!)).raw
        #expect(red.colorID == 5 && red.colorName == "Red" && red.categoryName == "Misc")
    }

    @Test func changelogIsReplayedInOrder() {
        // A → B then B → C ends at C, even though B never existed here.
        #expect(outcome(raw("P", "9a"), .changelogID(1)).0.item?.id == "9c")
        // A key with two outgoing entries takes the first one the writer hadn't seen; later entries are a reused id.
        #expect(outcome(raw("P", "8"), .changelogID(1)).0.item?.id == "8a")
        #expect(outcome(raw("P", "8"), .changelogID(245)).0.item?.id == "8b")
        #expect(outcome(raw("P", "8"), .unknown).0.item?.id == "8a")
        // An entry older than the hop that led to its key happened to a different item: 7 → 7b stops there.
        #expect(outcome(raw("P", "7"), .changelogID(1)).0.item?.id == "7b")
    }

    @Test func ambiguousNamesStayUnresolved() {
        let twin = raw("P", "nope", itemName: "twin")
        let (reference, result) = outcome(twin)
        #expect(result == .failed && reference == .unresolved(twin))
        // An ambiguous name still lets a unique id match.
        #expect(outcome(raw("P", "8A", itemName: "twin")).0.item?.id == "8a")
    }

    @Test func sourcesWithoutAnItemTypeMatchByNameOrIDAcrossTypes() {
        let (byID, idResult) = outcome(raw(nil, "6020-1", color: BrickLink.Color.invalidID))
        #expect(idResult == .changelog && byID.item?.id == "6020-1" && byID.item?.itemTypeID == "S")
        let (byName, nameResult) = outcome(raw(nil, "", itemName: "brick 2 x 4"))
        #expect(nameResult == .changelog && byName.item?.id == "3001")
        #expect(outcome(raw(nil, "nope", itemName: "twin")).1 == .failed)
    }
}
