import Foundation

extension WorkspaceActions {
    public nonisolated static let maximumPageSize = 500

    /// A page of an inventory's lots in inventory order, optionally filtered as the app's search field filters
    /// (`3001`, `color:red`, `qty>5`, `-used`…).
    public func lots(in id: InventoryID, filter: String? = nil, offset: Int = 0, limit: Int = 100) async throws -> LotPage {
        guard offset >= 0, limit > 0 else { throw ActionError.invalidArgument(String(localized: "The offset can’t be negative and the limit must be positive.")) }
        let document = try await document(id)
        let filters = filter.map(BrickLink.Filter.parse) ?? []
        let rows = document.inventory.rows(matching: filters)
        let limit = min(limit, Self.maximumPageSize)
        let page = rows.dropFirst(offset).prefix(limit)
        let end = offset + page.count
        return LotPage(inventory: summary(document.id), matchingLots: rows.count, offset: offset,
                       lots: page.map(LotRecord.init), nextOffset: end < rows.count ? end : nil)
    }

    /// Adds lots (each with a fresh identity) to the end of an inventory, as one undo step.
    public func addLots(_ newLots: [NewLot], to id: InventoryID) async throws -> EditResult {
        let catalog = try await catalog()
        var lots: [BrickLink.Lot] = []
        for new in newLots {
            let item = try resolve(new.item, in: catalog)
            var lot = BrickLink.Lot(reference: .resolved(item, try colorChoice(new.values.color, for: item, in: catalog)))
            lot.quantity = 1
            try write(new.values, to: &lot, catalog: catalog)
            lots.append(lot)
        }
        let document = try await document(id)
        let edit = BrickLink.InventoryEdit.add(lots: lots)
        let result = try await apply(edit, to: document)
        return editResult(document, result, edit: edit, lots: Set(result.insertedLots))
    }

    /// Changes the lots at `indexes` (as `lots(in:)` numbers them), as one undo step.
    public func editLots(at indexes: [Int], in id: InventoryID, changes: LotChanges) async throws -> EditResult {
        let document = try await document(id)
        let ids = try lotIDs(at: indexes, in: document)
        let catalog = workspace.catalog.catalog
        var edits: [BrickLink.InventoryEdit] = []
        var values: [BrickLink.LotValue] = []
        if let reference = changes.item {
            guard let catalog else { throw ActionError.catalogUnavailable }
            values.append(.item(to: try resolve(reference, in: catalog)))
        }
        if let color = changes.color {
            guard let catalog else { throw ActionError.catalogUnavailable }
            values.append(.color(to: .color(try resolve(color, in: catalog))))
        }
        if let condition = changes.condition { values.append(.condition(to: condition)) }
        if let completeness = changes.completeness { values.append(.subCondition(to: completeness)) }
        if let status = changes.status { values.append(.status(to: status)) }
        if let retain = changes.retain { values.append(.retain(to: retain)) }
        if let stockroom = changes.stockroom { values.append(.stockroom(to: stockroom)) }
        if !values.isEmpty { edits.append(.set(values: values, lots: ids)) }
        for (field, value) in changes.numbers {
            edits.append(.modify(field: field, operation: .set(to: value), lots: ids))
        }
        for (field, text) in changes.texts {
            edits.append(.editText(field: field, operation: .set(to: text), lots: ids))
        }
        for adjustment in changes.adjustments {
            edits.append(.modify(field: adjustment.field, operation: adjustment.operation, lots: ids))
        }
        guard !edits.isEmpty else { throw ActionError.invalidArgument(String(localized: "There’s nothing to change.")) }
        let edit = edits.count == 1 ? edits[0] : .group(edits: edits, name: String(localized: "Edit Lots"))
        let result = try await apply(edit, to: document)
        return editResult(document, result, edit: edit, lots: ids)
    }

    /// Removes the lots at `indexes`, as one undo step. Later lots move up.
    public func removeLots(at indexes: [Int], from id: InventoryID) async throws -> EditResult {
        let document = try await document(id)
        let ids = try lotIDs(at: indexes, in: document)
        let edit = BrickLink.InventoryEdit.remove(lots: ids)
        let result = try await apply(edit, to: document)
        return editResult(document, result, edit: edit, lots: [])
    }

    /// Parts out `item`: its parts become lots of a new library inventory named after the item (or `name`), or
    /// are added to `inventory`, combined with lots of the same parts.
    /// - Parameters:
    ///   - color: For items that come in colors, the color to part out (the item's default otherwise).
    ///   - extraParts: The status of the spare parts packed with the item; `.exclude` leaves them out.
    public func importPartInventory(_ reference: ItemReference, color: ColorReference? = nil, quantity: Int = 1,
                                    condition: BrickLink.Condition = .new, extraParts: BrickLink.Status = .extra,
                                    into inventory: InventoryID? = nil, named name: String? = nil) async throws -> InventorySummary {
        guard quantity > 0 else { throw ActionError.invalidArgument(String(localized: "The quantity must be at least 1.")) }
        let catalog = try await catalog()
        let item = try resolve(reference, in: catalog)
        guard item.hasInventory else { throw ActionError.noPartInventory(item: item.name) }
        let partColor = try color.map { try resolve($0, in: catalog) }
        var options = BrickLink.PartOutOptions(quantity: quantity, condition: condition, extraStatus: extraParts)
        if extraParts == .exclude { options.inclusions.remove(.extras) }
        let lots = item.partOut(color: partColor, options: options)
        if let inventory {
            let document = try await document(inventory)
            try await apply(.add(lots: lots, consolidatingWith: .combining), to: document)
            return summary(document.id)
        }
        var parts = BrickLink.Inventory(lots: lots, currencyCode: Locale.current.currency?.identifier ?? "USD")
        parts.purpose = .collection
        let title = name ?? (quantity == 1 ? "\(item.id) \(item.name)" : "\(quantity) × \(item.id) \(item.name)")
        let id = try await workspace.saveToLibrary(parts, named: title.replacing(/[\/:]/, with: "-"))
        return summary(id)
    }

    // MARK: Helpers

    func lotIDs(at indexes: [Int], in document: InventoryDocument) throws -> Set<BrickLink.Lot.ID> {
        guard !indexes.isEmpty else { throw ActionError.invalidArgument(String(localized: "Choose at least one lot.")) }
        let lots = document.inventory.lots
        return try Set(indexes.map { index in
            guard lots.indices.contains(index) else { throw ActionError.lotNotFound(index: index) }
            return lots[index].id
        })
    }

    private func editResult(_ document: InventoryDocument, _ result: BrickLink.InventoryEdit.Result,
                            edit: BrickLink.InventoryEdit, lots ids: Set<BrickLink.Lot.ID>) -> EditResult {
        let inventory = document.inventory
        let rows = inventory.lots.indices.filter { ids.contains(inventory.lots[$0].id) }.map { LotRecord(inventory.row(at: $0)) }
        return EditResult(inventory: summary(document.id), changedLots: result.changedLots,
                          lots: rows, undoName: result.isEmpty ? "" : edit.actionName)
    }

    /// Writes the values a new lot is given (edits of existing lots go through `InventoryEdit`).
    private func write(_ changes: LotChanges, to lot: inout BrickLink.Lot, catalog: BrickLink.Catalog) throws {
        if let condition = changes.condition { lot.condition = condition }
        if let completeness = changes.completeness { lot.subCondition = completeness }
        if let status = changes.status { lot.status = status }
        if let retain = changes.retain { lot.retain = retain }
        if let stockroom = changes.stockroom { lot.stockroom = stockroom }
        for (field, value) in changes.numbers {
            guard field.numberLimits?.accepts(value) ?? false else {
                throw ActionError.invalidArgument(String(localized: "\(value.formatted()) isn’t a valid \(field.title)."))
            }
            field.setNumber(value, on: &lot, base: nil)
        }
        for (field, text) in changes.texts { field.setText(text, on: &lot) }
        if !changes.adjustments.isEmpty {
            var single = BrickLink.Inventory(lots: [lot])
            for adjustment in changes.adjustments {
                try single.apply(.modify(field: adjustment.field, operation: adjustment.operation, lots: [lot.id]))
            }
            lot = single.lots[0]
        }
    }
}
