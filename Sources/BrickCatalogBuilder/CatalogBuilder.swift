import BrickCore
import CryptoKit
import Foundation

/// Builds a BKCT catalog (`CatalogWriter`) from Rebrickable's CSV downloads (https://rebrickable.com/downloads/), re-keyed
/// to BrickLink ids with Rebrickable's own mapping tables. The data is sourced from Rebrickable; keep that credit with
/// anything published.
///
/// Uses `colors`, `color_mappings`, `parts`, `part_mappings`, `part_categories`, `sets`, `set_mappings`, `themes`,
/// `minifigs`, `elements`, `inventories`, `inventory_parts`, `inventory_sets`, `inventory_minifigs` (`.csv`).
/// Rebrickable has no weights, gear, books, catalogs, instructions or original boxes, and no changelog.
public struct CatalogBuilder {
    public static let attribution = "Catalog data sourced from Rebrickable (rebrickable.com)."

    public struct Report: Sendable {
        public var itemCounts: [Character: Int] = [:]
        public var colors = 0
        public var categories = 0
        public var pccs = 0
        public var inventoryLots = 0
        /// Items without a BrickLink mapping keep Rebrickable's id (`unmappedParts`), colors without one are dropped.
        public var unmappedParts = 0
        public var unmappedMinifigs = 0
        public var droppedLots = 0
        public var droppedColors: [String] = []
        /// Entries of the LDraw part map, and mapping rows without a usable LDraw id (`n/a`).
        public var ldrawParts: [BrickLink.LDrawPartMap.Status: Int] = [:]
        public var skippedLDrawMappings = 0
    }

    public let directory: URL
    public var generationDate: Date
    /// Adds the LDraw part map (`Catalog.ldrawPartMap()`).
    public var includesLDrawParts: Bool

    public init(directory: URL, generationDate: Date = .now, includesLDrawParts: Bool = false) {
        self.directory = directory
        self.generationDate = generationDate
        self.includesLDrawParts = includesLDrawParts
    }

    private struct RawItem {
        var type: Character
        var id: String
        var name: String
        var categoryID: UInt32?
        var year: Int?
        var lastYear: Int?
        var alternateIDs: [String] = []
        var colors = Set<Int>()
        var pccs: [(UInt32, Int)] = []
        var consistsOf: [BrickLink.ConsistsOf] = []
        var appears: [Int: [(quantity: Int, itemIndex: Int)]] = [:]
    }

    /// Themes share the category id space with part categories.
    static let themeOffset: UInt32 = 1_000_000

    private func table(_ name: String) throws -> CSVTable {
        let url = directory.appending(path: "\(name).csv")
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { throw BuildError.missing("\(name).csv") }
        return try CSVTable(contentsOf: url)
    }

    public func build() throws -> (CatalogWriter, Report) {
        var report = Report()
        var writer = CatalogWriter(generationDate: generationDate)

        // Colors, keyed by BrickLink id. Rebrickable's own ids (0 = Black) never leave this function.
        let colorMappings = try table("color_mappings")
        let (cmID, cmSystem, cmExt, cmDescr) = (try colorMappings.column("id"), try colorMappings.column("ext_system"),
                                                 try colorMappings.column("ext_id"), try colorMappings.column("ext_descr"))
        var blColor: [Int: (id: UInt32, name: String)] = [:]
        // A color can list several LDraw ids (Black: 256 Rubber_Black, then 0). The export id is the color's own; the
        // others are only accepted on import.
        var ldrawColor: [Int: Int32] = [:]
        var exportedLDraw: Set<Int> = []
        let cmExport = try colorMappings.column("is_export_id")
        try colorMappings.forEachRow { row in
            guard let id = Int(row[cmID]) else { return }
            switch row[cmSystem] {
            case "BL":
                guard blColor[id] == nil, let ext = UInt32(row[cmExt]) else { return }
                blColor[id] = (ext, Self.firstName(row[cmDescr]) ?? "")
            case "LD":
                guard let ext = Int32(row[cmExt]) else { return }
                let isExport = row[cmExport] == "True" && exportedLDraw.insert(id).inserted
                if isExport || ldrawColor[id] == nil { ldrawColor[id] = ext }
            default: break
            }
        }
        let colorTable = try table("colors")
        let (cID, cName, cRGB, cTrans, cFrom, cTo) = (try colorTable.column("id"), try colorTable.column("name"), try colorTable.column("rgb"),
                                                      try colorTable.column("is_trans"), try colorTable.column("y1"), try colorTable.column("y2"))
        var colors: [BrickLink.Color] = [BrickLink.Color(id: 0, name: "(Not Applicable)", rgb: nil, type: [])]
        var seenColors: Set<UInt32> = [0]
        try colorTable.forEachRow { row in
            guard let id = Int(row[cID]) else { return }
            guard let mapped = blColor[id], seenColors.insert(mapped.id).inserted else {
                if blColor[id] == nil { report.droppedColors.append(row[cName]) }
                return
            }
            colors.append(BrickLink.Color(id: mapped.id, name: mapped.name.isEmpty ? row[cName] : mapped.name, rgb: Self.rgb(row[cRGB]),
                                          type: row[cTrans] == "True" ? .transparent : .solid, ldrawID: ldrawColor[id] ?? -1,
                                          yearReleased: Int(row[cFrom]), yearLastProduced: Int(row[cTo])))
        }
        colors.sort { $0.id < $1.id }
        writer.colors = colors
        report.colors = colors.count
        let colorIndexByBL = Dictionary(uniqueKeysWithValues: colors.enumerated().map { ($1.id, $0) })
        let colorIndexByRB = blColor.compactMapValues { colorIndexByBL[$0.id] }

        // Id mappings: Rebrickable part → BrickLink ids (exports first), set/minifig → BrickLink id.
        let partMappings = try table("part_mappings")
        let (pmNum, pmSystem, pmExt, pmExport) = (try partMappings.column("part_num"), try partMappings.column("ext_system"),
                                                  try partMappings.column("ext_id"), try partMappings.column("is_export_id"))
        var partIDs: [String: [String]] = [:]
        try partMappings.forEachRow { row in
            guard row[pmSystem] == "BL", !row[pmExt].isEmpty else { return }
            if row[pmExport] == "True" { partIDs[row[pmNum], default: []].insert(row[pmExt], at: 0) } else { partIDs[row[pmNum], default: []].append(row[pmExt]) }
        }
        let setMappings = try table("set_mappings")
        let (smNum, smSystem, smExt) = (try setMappings.column("set_num"), try setMappings.column("ext_system"), try setMappings.column("ext_id"))
        var setIDs: [String: String] = [:]
        try setMappings.forEachRow { row in
            if row[smSystem] == "BL", setIDs[row[smNum]] == nil, !row[smExt].isEmpty { setIDs[row[smNum]] = row[smExt] }
        }

        // Items.
        var raw: [RawItem] = []
        var partCategories: [UInt32: String] = [:]
        var themes: [UInt32: String] = [:]
        let categoryTable = try table("part_categories")
        let (pcID, pcName) = (try categoryTable.column("id"), try categoryTable.column("name"))
        try categoryTable.forEachRow { row in if let id = UInt32(row[pcID]) { partCategories[id] = row[pcName] } }
        let themeTable = try table("themes")
        let (thID, thName) = (try themeTable.column("id"), try themeTable.column("name"))
        try themeTable.forEachRow { row in if let id = UInt32(row[thID]) { themes[id + Self.themeOffset] = row[thName] } }

        var blPart: [String: String] = [:]   // Rebrickable part → BrickLink id used
        let partTable = try table("parts")
        let (ptNum, ptName, ptCat) = (try partTable.column("part_num"), try partTable.column("name"), try partTable.column("part_cat_id"))
        try partTable.forEachRow { row in
            let ids = partIDs[row[ptNum]]
            if ids == nil { report.unmappedParts += 1 }
            let id = ids?.first ?? row[ptNum]
            blPart[row[ptNum]] = id
            var item = RawItem(type: "P", id: id, name: row[ptName], categoryID: UInt32(row[ptCat]))
            item.alternateIDs = Array(ids?.dropFirst() ?? [])
            raw.append(item)
        }
        if includesLDrawParts {
            let map = try ldrawPartMap(catalogIDs: blPart, report: &report)
            for entry in map.entries { report.ldrawParts[entry.status, default: 0] += 1 }
            writer.ldrawPartMap = map
        }
        var blSet: [String: (type: Character, id: String)] = [:]
        let setTable = try table("sets")
        let (stNum, stName, stYear, stTheme) = (try setTable.column("set_num"), try setTable.column("name"), try setTable.column("year"),
                                                try setTable.column("theme_id"))
        try setTable.forEachRow { row in
            let id = setIDs[row[stNum]] ?? row[stNum]
            blSet[row[stNum]] = ("S", id)
            var item = RawItem(type: "S", id: id, name: row[stName], categoryID: UInt32(row[stTheme]).map { $0 + Self.themeOffset })
            item.year = Int(row[stYear])
            raw.append(item)
        }
        let figTable = try table("minifigs")
        let (fgNum, fgName) = (try figTable.column("fig_num"), try figTable.column("name"))
        try figTable.forEachRow { row in
            if setIDs[row[fgNum]] == nil { report.unmappedMinifigs += 1 }
            let id = setIDs[row[fgNum]] ?? row[fgNum]
            blSet[row[fgNum]] = ("M", id)
            raw.append(RawItem(type: "M", id: id, name: row[fgName], categoryID: nil))
        }

        raw.sort { a, b in
            a.type != b.type ? a.type.asciiValue! < b.type.asciiValue! : Array(a.id.utf8).lexicographicallyPrecedes(Array(b.id.utf8))
        }
        var unique: [RawItem] = []
        for item in raw where !(unique.last.map { $0.type == item.type && $0.id == item.id } ?? false) { unique.append(item) }
        raw = unique
        var itemIndex: [String: Int] = [:]
        for (i, item) in raw.enumerated() { itemIndex["\(item.type)\(item.id)"] = i }

        // Part color codes (LEGO element ids).
        let elementTable = try table("elements")
        let (elID, elPart, elColor) = (try elementTable.column("element_id"), try elementTable.column("part_num"), try elementTable.column("color_id"))
        try elementTable.forEachRow { row in
            guard let code = UInt32(row[elID]), let part = blPart[row[elPart]], let index = itemIndex["P\(part)"],
                  let color = Int(row[elColor]).flatMap({ colorIndexByRB[$0] }) else { return }
            raw[index].pccs.append((code, color))
            raw[index].colors.insert(color)
            report.pccs += 1
        }

        // Inventories: the newest version of each set's or minifigure's inventory.
        let inventoryTable = try table("inventories")
        let (ivID, ivVersion, ivSet) = (try inventoryTable.column("id"), try inventoryTable.column("version"), try inventoryTable.column("set_num"))
        var newest: [String: (version: Int, id: String)] = [:]
        try inventoryTable.forEachRow { row in
            let version = Int(row[ivVersion]) ?? 0
            if (newest[row[ivSet]]?.version ?? -1) < version { newest[row[ivSet]] = (version, row[ivID]) }
        }
        var parentOfInventory: [String: Int] = [:]
        for (set, entry) in newest {
            if let key = blSet[set], let index = itemIndex["\(key.type)\(key.id)"] { parentOfInventory[entry.id] = index }
        }
        func addLot(parent: Int, child: Int?, color: Int?, quantity: Int, extra: Bool) {
            guard let child, let color, quantity > 0 else { report.droppedLots += 1; return }
            raw[parent].consistsOf.append(.init(quantity: quantity, itemIndex: child, colorIndex: color, isExtra: extra))
            if !extra { raw[child].appears[color, default: []].append((quantity, parent)) }
            raw[child].colors.insert(color)
            report.inventoryLots += 1
        }
        let notApplicable = colorIndexByBL[0]!
        let partsTable = try table("inventory_parts")
        let (ipInv, ipPart, ipColor, ipQty, ipSpare) = (try partsTable.column("inventory_id"), try partsTable.column("part_num"),
                                                        try partsTable.column("color_id"), try partsTable.column("quantity"),
                                                        try partsTable.column("is_spare"))
        try partsTable.forEachRow { row in
            guard let parent = parentOfInventory[row[ipInv]] else { return }
            addLot(parent: parent, child: blPart[row[ipPart]].flatMap { itemIndex["P\($0)"] }, color: Int(row[ipColor]).flatMap { colorIndexByRB[$0] },
                   quantity: Int(row[ipQty]) ?? 0, extra: row[ipSpare] == "True")
        }
        let setsTable = try table("inventory_sets")
        let (isInv, isSet, isQty) = (try setsTable.column("inventory_id"), try setsTable.column("set_num"), try setsTable.column("quantity"))
        try setsTable.forEachRow { row in
            guard let parent = parentOfInventory[row[isInv]] else { return }
            addLot(parent: parent, child: blSet[row[isSet]].flatMap { itemIndex["\($0.type)\($0.id)"] }, color: notApplicable,
                   quantity: Int(row[isQty]) ?? 0, extra: false)
        }
        let figsTable = try table("inventory_minifigs")
        let (imInv, imFig, imQty) = (try figsTable.column("inventory_id"), try figsTable.column("fig_num"), try figsTable.column("quantity"))
        try figsTable.forEachRow { row in
            guard let parent = parentOfInventory[row[imInv]] else { return }
            addLot(parent: parent, child: blSet[row[imFig]].flatMap { itemIndex["\($0.type)\($0.id)"] }, color: notApplicable,
                   quantity: Int(row[imQty]) ?? 0, extra: false)
        }

        // Items without a year take the range of the sets they appear in.
        for i in raw.indices where raw[i].year == nil {
            let years = raw[i].appears.values.flatMap { $0 }.compactMap { raw[$0.itemIndex].year }
            raw[i].year = years.min()
            raw[i].lastYear = years.max()
        }

        // Item types and categories.
        struct TypeSpec { var code: Character; var name: String; var inventories: Bool; var colors: Bool; var subConditions: Bool }
        let specs = [TypeSpec(code: "M", name: "Minifigure", inventories: true, colors: false, subConditions: false),
                     TypeSpec(code: "P", name: "Part", inventories: false, colors: true, subConditions: false),
                     TypeSpec(code: "S", name: "Set", inventories: true, colors: false, subConditions: true)]
        let typeIndex = Dictionary(uniqueKeysWithValues: specs.enumerated().map { ($1.code, $0) })
        let categoryNames = partCategories.merging(themes) { a, _ in a }
        let usedCategories = Set(raw.compactMap(\.categoryID)).filter { categoryNames[$0] != nil }
        let categoryIDs = usedCategories.sorted()
        let categoryIndex = Dictionary(uniqueKeysWithValues: categoryIDs.enumerated().map { ($1, $0) })
        var years: [UInt32: (Int, Int)] = [:]
        var inventoryTypes: [UInt32: Set<Int>] = [:]
        var typeCategories: [Character: Set<Int>] = [:]
        for item in raw {
            guard let id = item.categoryID, let category = categoryIndex[id] else { continue }
            typeCategories[item.type, default: []].insert(category)
            if specs[typeIndex[item.type]!].inventories { inventoryTypes[id, default: []].insert(typeIndex[item.type]!) }
            if let year = item.year {
                let range = years[id] ?? (year, year)
                years[id] = (min(range.0, year), max(range.1, item.lastYear ?? year))
            }
        }
        writer.categories = categoryIDs.map { id in
            BrickLink.Category(id: id, name: categoryNames[id] ?? "", yearReleased: years[id]?.0, yearLastProduced: years[id]?.1,
                               yearRecency: years[id]?.1, inventoryItemTypeIndexes: inventoryTypes[id] ?? [])
        }
        report.categories = categoryIDs.count
        writer.itemTypes = specs.map { spec in
            BrickLink.ItemType(code: spec.code.asciiValue!, name: spec.name, hasInventories: spec.inventories, hasColors: spec.colors,
                               hasWeight: true, hasSubConditions: spec.subConditions,
                               categoryIndexes: (typeCategories[spec.code] ?? []).sorted().map(UInt16.init))
        }

        for item in raw {
            let appearsIn = item.appears.keys.sorted().map { color in
                BrickLink.AppearsIn(colorIndex: color, entries: item.appears[color]!.sorted { $0.itemIndex < $1.itemIndex }.map { ($0.quantity, $0.itemIndex) })
            }
            try writer.append(BrickLink.CatalogItem(
                id: item.id, name: item.name, itemTypeIndex: typeIndex[item.type], yearReleased: item.year, yearLastProduced: item.lastYear,
                categoryIndexes: item.categoryID.flatMap { categoryIndex[$0] }.map { [$0] } ?? [],
                knownColorIndexes: item.colors.sorted(), consistsOf: item.consistsOf, appearsIn: appearsIn,
                pccs: item.pccs.sorted { $0.0 < $1.0 }.map { .init(code: $0.0, colorIndex: $0.1) },
                alternateIDs: item.alternateIDs.joined(separator: ",")))
            report.itemCounts[item.type, default: 0] += 1
        }
        return (writer, report)
    }

    /// Joins Rebrickable's LDraw and BrickLink part mappings on its own part. Every row counts, so a part that more than
    /// one row claims stays ambiguous instead of the import row winning.
    private func ldrawPartMap(catalogIDs: [String: String], report: inout Report) throws -> BrickLink.LDrawPartMap {
        typealias Map = BrickLink.LDrawPartMap
        struct Mapping { var part, external: String; var isExport, isImport: Bool }
        let table = try table("part_mappings")
        let (num, system, ext, export, importing) = (try table.column("part_num"), try table.column("ext_system"), try table.column("ext_id"),
                                                     try table.column("is_export_id"), try table.column("is_import_id"))
        var ldraw: [Mapping] = []
        var brickLink: [String: [Mapping]] = [:]
        try table.forEachRow { row in
            let mapping = Mapping(part: row[num], external: row[ext], isExport: row[export] == "True", isImport: row[importing] == "True")
            switch row[system] {
            case "LD": ldraw.append(mapping)
            case "BL" where !mapping.external.isEmpty: brickLink[mapping.part, default: []].append(mapping)
            default: break
            }
        }
        // Rebrickable's id for one part can be BrickLink's for another, and the catalog has one item for both.
        let mixedIDs = Set(catalogIDs.filter { brickLink[$0.key] == nil }.values)
            .intersection(catalogIDs.filter { brickLink[$0.key] != nil }.values)

        var candidates: [String: [Map.Candidate]] = [:]
        for mapping in ldraw {
            guard let id = Map.normalizedID(mapping.external) else { report.skippedLDrawMappings += 1; continue }
            var flags: Map.Candidate.Flags = []
            if mapping.isImport { flags.insert(.ldrawImport) }
            if mapping.isExport { flags.insert(.ldrawExport) }
            func add(_ partID: String, _ source: Map.IDSource, _ extra: Map.Candidate.Flags) {
                var candidate = Map.Candidate(rebrickableID: mapping.part, partID: partID, idSource: source, flags: flags.union(extra))
                if mixedIDs.contains(partID) { candidate.flags.insert(.mixedItem) }
                // Ids that only differ in case are the same file.
                if let same = candidates[id]?.firstIndex(where: { $0.rebrickableID == mapping.part && $0.partID == partID && $0.idSource == source }) {
                    candidates[id]![same].flags.formUnion(candidate.flags)
                } else {
                    candidates[id, default: []].append(candidate)
                }
            }
            // Other BrickLink ids are only alternates, unless there's no export.
            let rows = brickLink[mapping.part] ?? []
            let exports = rows.filter(\.isExport)
            for row in exports.isEmpty ? rows : exports { add(row.external, .brickLink, row.isImport ? .brickLinkImport : []) }
            if rows.isEmpty { add(mapping.part, .rebrickable, []) }
        }
        let source = try Data(contentsOf: directory.appending(path: "part_mappings.csv"), options: .alwaysMapped)
        return Map(attribution: Self.attribution, sourceSHA256: SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined(),
                   entries: candidates.map { .init(ldrawID: $0, candidates: $1) })
    }

    public enum BuildError: Error, LocalizedError {
        case missing(String)
        public var errorDescription: String? {
            switch self { case let .missing(what): "Missing \(what) in the Rebrickable download folder." }
        }
    }

    static func rgb(_ hex: String) -> BrickLink.RGBA? {
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        return .init(red: UInt8(value >> 16 & 0xff), green: UInt8(value >> 8 & 0xff), blue: UInt8(value & 0xff))
    }

    /// The first name of `["Black"]`-style descriptions.
    static func firstName(_ descriptions: String) -> String? {
        guard let data = descriptions.data(using: .utf8), let names = try? JSONSerialization.jsonObject(with: data) as? [String] else { return nil }
        return names.first
    }
}
