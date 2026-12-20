import BrickCore
import Foundation

extension BrickLink.CollectionImport {
    /// Brickset → My Sets → Export → CSV. SetID is internal to Brickset, and OwnCount and
    /// WantCount are site-wide statistics, even when they appear in a collection export.
    static func brickset(header: [String], rows: ArraySlice<[String]>, catalog: BrickLink.Catalog?, locationColumn: Int?) -> Self? {
        let columns = header.map(BrickLink.CSV.normalized)
        func column(_ name: String) -> Int? { columns.firstIndex(of: name) }
        let figureNumber = column("minifignumber"), variant = column("variant"), owned = column("qtyowned")
        let figures = figureNumber != nil
        guard let number = figureNumber ?? column("number"),
              figures || column("setid") != nil || (variant != nil && owned != nil) else { return nil }

        // For figures QtyOwned includes copies in sets. Never fall back to it for a blank
        // QtyOwnedLoose cell; a file without the entire column needs explicit confirmation.
        let loose = figures ? column("qtyownedloose") : nil
        let title = figures ? String(localized: "Brickset Minifigures") : String(localized: "Brickset Sets")
        for key in ["minifignumber", "number", "variant", "own", "qtyowned", "qtyownedloose", "qtyownednew", "qtyownedused"] {
            if columns.firstIndex(of: key) != columns.lastIndex(of: key) {
                return Self(title: title, warnings: [String(localized: "Repeated item or ownership columns. Check the export before importing.")])
            }
        }
        guard figures || variant != nil, let quantity = loose ?? owned else {
            return Self(title: title, warnings: [String(localized: "Export your owned items as CSV from My Sets on Brickset.")])
        }
        let own = column("own"), notes = column("usernotes"), name = column(figures ? "minifigname" : "setname")
        let new = column("qtyownednew"), used = column("qtyownedused")
        let type: Character = figures ? "M" : "S"
        var result = Self(title: title, requiresLooseConfirmation: figures && loose == nil)
        var skipped = 0, invalidConditions = 0
        for row in rows {
            func cell(_ index: Int?) -> String {
                guard let index, row.indices.contains(index) else { return "" }
                return row[index].trimmingCharacters(in: .whitespacesAndNewlines)
            }
            func count(_ index: Int?) -> Int? {
                let text = cell(index)
                return text.isEmpty ? 0 : UInt32(text).map(Int.init)
            }
            if let own, !["X", "1", "TRUE", "YES"].contains(cell(own).uppercased()) { continue }
            guard let total = count(quantity) else { skipped += 1; continue }
            guard total > 0 else { continue }
            let id = cell(number), suffix = cell(variant)
            guard !id.isEmpty, figures || !suffix.isEmpty else { skipped += 1; continue }
            let sourceID = figures ? id : "\(id)-\(suffix)"
            let catalogID = figures ? sourceID : BrickLink.RebrickableMapping.bricksetSetID(sourceID)
            let reference: BrickLink.Reference
            if let catalogID, let item = catalog?.item(typeID: type, id: catalogID), let color = catalog?.color(id: 0) {
                reference = .resolved(item, .color(color))
            } else {
                var raw = BrickLink.RawReference(itemTypeID: type, itemID: sourceID, colorID: 0)
                raw.itemName = cell(name)
                reference = .unresolved(raw)
            }

            func append(_ amount: Int, _ condition: BrickLink.Condition?) {
                guard amount > 0 else { return }
                var lot = BrickLink.Lot(reference: reference)
                lot.quantity = amount
                lot.collectionCondition = condition
                if let notes, row.indices.contains(notes) { lot.comments = row[notes] }
                lot.remarks = cell(locationColumn)
                result.append(lot)
            }
            // Set condition counts are a breakdown, not additional copies. The remainder
            // has no recorded condition. Brickset's figure export has no condition split.
            if figures {
                append(total, nil)
            } else if let n = count(new), let u = count(used), n + u <= total {
                append(n, .new)
                append(u, .used)
                append(total - n - u, nil)
            } else {
                invalidConditions += 1
                append(total, nil)
            }
        }
        if skipped > 0 {
            result.warnings.append(String(localized: "Skipped \(skipped) rows with invalid item numbers or quantities."))
        }
        if invalidConditions > 0 {
            result.warnings.append(String(localized: "Left condition blank for \(invalidConditions) rows with inconsistent new and used counts."))
        }
        return result
    }
}
