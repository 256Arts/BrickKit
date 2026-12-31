import BrickCore
import Foundation

extension BrickLink.CollectionImport {
    /// Set List and Part List CSVs. The inventory ID selects a set's contents, not its owner's list.
    /// A Part List and a breakdown of sets can have the same three columns, so always ask first.
    static func rebrickable(header: [String], rows: ArraySlice<[String]>, catalog: BrickLink.Catalog?,
                            locationColumn: Int?, listColumn: Int? = nil) -> Self? {
        let fields = header.map(BrickLink.CSV.normalized)
        func column(_ name: String) -> Int? {
            guard let index = fields.firstIndex(of: name), index == fields.lastIndex(of: name) else { return nil }
            return index
        }
        guard let quantityColumn = column("quantity") else { return nil }
        let idColumn: Int, colorColumn: Int?
        if let part = column("part"), let color = column("color") {
            (idColumn, colorColumn) = (part, color)
        } else if let set = column("setnumber"), column("includesspares") != nil, column("inventoryid") != nil,
                  !fields.contains("part") {
            (idColumn, colorColumn) = (set, nil)
        } else {
            return nil
        }

        let spareColumn = column("isspare")
        let title = colorColumn == nil ? String(localized: "Rebrickable Set List") : String(localized: "Rebrickable Part List")
        var result = Self(title: title, requiresLooseConfirmation: colorColumn != nil)
        var skipped = 0
        for row in rows {
            func cell(_ index: Int?) -> String {
                guard let index, row.indices.contains(index) else { return "" }
                return row[index].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let id = cell(idColumn)
            guard !id.isEmpty, let quantity = UInt32(cell(quantityColumn)), quantity > 0 else {
                skipped += 1
                continue
            }
            let reference = rebrickableReference(id: id, color: colorColumn.map { cell($0) }, catalog: catalog)
            var lot = BrickLink.Lot(reference: reference)
            lot.quantity = Int(quantity)
            lot.collectionCondition = nil
            lot.remarks = cell(locationColumn)
            if colorColumn != nil, cell(spareColumn).lowercased() == "true" { lot.status = .extra }
            result.append(lot, list: cell(listColumn))
        }
        if skipped > 0 {
            result.warnings.append(String(localized: "Skipped \(skipped) rows with invalid item numbers or quantities."))
        }
        return result
    }

    /// Keep both source IDs together on a miss. In particular Rebrickable 0 is black, not BrickLink 0.
    private static func rebrickableReference(id: String, color: String?, catalog: BrickLink.Catalog?) -> BrickLink.Reference {
        typealias Mapping = BrickLink.RebrickableMapping
        let type: Character = color == nil ? "S" : "P"
        let itemID = color == nil ? Mapping.setID(id) : Mapping.partID(id)
        let colorID: UInt32? = if let color { Int(color).flatMap(Mapping.colorID) } else { 0 }
        if let catalog, let itemID, let colorID, let item = catalog.item(typeID: type, id: itemID),
           let color = catalog.color(id: colorID) {
            return .resolved(item, .color(color))
        }
        var raw = BrickLink.RawReference(itemTypeID: type, itemID: id, colorID: 0)
        if let color {
            raw.colorID = UInt32(color) ?? BrickLink.Color.invalidID
            if raw.colorID == BrickLink.Color.invalidID { raw.colorName = color }
        }
        return .unresolved(raw)
    }
}
