import Foundation

/// What App Intents and the MCP server can do with a workspace: one layer, so Shortcuts, Siri and assistants
/// behave the same way.
///
/// Every change goes through `InventoryDocument.apply(_:)`, so it's one step in the inventory's undo history
/// (the app's Edit > Undo takes it back) and is saved right away. Calls check everything they're given before
/// changing anything and throw `ActionError` (or an edit's own error) otherwise.
@MainActor
public struct WorkspaceActions {
    public let workspace: Workspace

    public init(workspace: Workspace) {
        self.workspace = workspace
    }

    // MARK: Inventories

    /// Every inventory: library files (by name), files opened in place, then BrickLink working copies.
    public func listInventories() async -> [InventorySummary] {
        await workspace.library.start()
        var ids = workspace.library.items.map(\.id)
        ids += workspace.recents.entries.map { InventoryID.recent($0.id) }
        ids += workspace.brickLinkCopies.keys.map(InventoryID.brickLink)
            .sorted { (workspace.title(for: $0) ?? "").localizedStandardCompare(workspace.title(for: $1) ?? "") == .orderedAscending }
        return ids.map(summary)
    }

    /// The inventory `text` names: an id from `listInventories()` (`library:Parts.bsx`), or a title (case doesn't matter).
    public func inventoryID(named text: String) async throws -> InventoryID {
        let text = text.trimmingCharacters(in: .whitespaces)
        if let id = InventoryID(text), workspace.title(for: id) != nil || isKnown(id) { return id }
        let inventories = await listInventories()
        if let match = inventories.first(where: { $0.title.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }),
           let id = match.inventoryID {
            return id
        }
        throw ActionError.inventoryNotFound(text)
    }

    /// Creates an empty inventory in the library (a collection; the system currency by default).
    public func createInventory(named name: String, currencyCode: String? = nil) async throws -> InventorySummary {
        let id = try await workspace.newInventory(named: name, currencyCode: currencyCode?.uppercased())
        return summary(id)
    }

    /// Asks the app to show an inventory (`Workspace.requestedInventory`).
    public func showInventory(_ id: InventoryID) async throws {
        _ = try await document(id)
        workspace.requestedInventory = id
    }

    /// Opens a file: `.bsx` files in place (outside the library they're remembered as recent files), BrickLink
    /// XML and CSV/TSV as new library inventories.
    public func openFile(at url: URL) async throws -> InventorySummary {
        guard let format = BrickLink.InventoryFileFormat(url: url) else {
            throw ActionError.importFailed(String(localized: "\(url.lastPathComponent) isn’t an inventory file."))
        }
        if format == .bsx {
            let id: InventoryID
            do { id = try workspace.open(url) } catch { throw ActionError.importFailed(error.localizedDescription) }
            return summary(try await document(id).id)
        }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let data: Data
        do { data = try await Task.detached { try FileCoordination.read(url).data }.value } catch {
            throw ActionError.importFailed(error.localizedDescription)
        }
        return try await importInventory(data, format: format, named: url.deletingPathExtension().lastPathComponent).inventory
    }

    /// Makes a library inventory from BrickLink XML (a mass upload file, store download or wanted list).
    public func importBrickLinkXML(_ data: Data, named name: String) async throws -> ImportResult {
        try await importInventory(data, format: .brickLinkXML, named: name)
    }

    /// Makes a library inventory from a file's contents (`.bsx`, BrickLink XML, or CSV/TSV with a header row).
    public func importInventory(_ data: Data, format: BrickLink.InventoryFileFormat, named name: String) async throws -> ImportResult {
        let catalog = await workspace.loadedCatalog()
        let imported: BrickLink.XMLImport
        do {
            imported = try await Task.detached { try BrickLink.importInventory(data, format: format, catalog: catalog) }.value
        } catch {
            throw ActionError.importFailed(String(describing: error))
        }
        let id = try await workspace.saveToLibrary(imported.inventory, named: name)
        return ImportResult(inventory: summary(id), lots: imported.lots.count,
                            incompleteLots: imported.report.invalidLotCount, correctedLots: imported.report.fixedLotCount)
    }

    /// Writes unsaved changes now, or (with `url`) writes a `.bsx` copy there. Returns where it was written.
    @discardableResult
    public func saveInventory(_ id: InventoryID, to url: URL? = nil) async throws -> URL {
        let document = try await document(id)
        guard let url else {
            await document.save()
            if let error = document.saveError { throw ActionError.saveFailed(error) }
            return document.fileURL
        }
        try await write(document.bsxData(), to: url)
        return url
    }

    /// The inventory as a BrickLink mass upload file. Excluded and incomplete lots are left out, and so are
    /// lots of any color or condition (wanted lists).
    public func brickLinkXML(_ id: InventoryID) async throws -> BrickLinkXMLExport {
        let document = try await document(id)
        let lots = document.inventory.lots
        let catalog = workspace.catalog.catalog
        let items = lots.brickLinkXMLItems(catalog: catalog)
        return BrickLinkXMLExport(xml: BrickLink.inventoryXML(items), lots: items.count, skippedLots: lots.count - items.count)
    }

    /// Writes `brickLinkXML(_:)` to a file.
    @discardableResult
    public func exportBrickLinkXML(_ id: InventoryID, to url: URL) async throws -> BrickLinkXMLExport {
        let export = try await brickLinkXML(id)
        try await write(Data(export.xml.utf8), to: url)
        return export
    }

    /// Takes back the inventory's last change (one undo step).
    public func undo(_ id: InventoryID) async throws -> String? {
        let document = try await document(id)
        guard document.canUndo else { return nil }
        let name = document.undoActionName
        document.undo()
        await document.save()
        return name
    }

    // MARK: Plumbing

    /// The summary of `id`, with lot counts when it's open.
    func summary(_ id: InventoryID) -> InventorySummary {
        let document = workspace.openDocument(for: id)
        return InventorySummary(id: id, title: document?.title ?? workspace.title(for: id) ?? id.description, document: document)
    }

    private func isKnown(_ id: InventoryID) -> Bool {
        switch id {
        case let .library(fileName): workspace.library.item(named: fileName) != nil
        case let .recent(uuid): workspace.recents.entry(uuid) != nil
        case let .brickLink(source): workspace.brickLinkCopies[source] != nil
        }
    }

    /// The document of `id` once it has loaded. A BrickLink inventory without a working copy is downloaded first.
    public func document(_ id: InventoryID) async throws -> InventoryDocument {
        var id = id
        if case let .brickLink(source) = id, workspace.brickLinkCopies[source] == nil {
            id = try await workspace.open(source)
        }
        if case .library = id { await workspace.library.start() }
        guard let document = workspace.document(for: id) else {
            throw ActionError.inventoryNotFound(workspace.title(for: id) ?? id.description)
        }
        for await state in Observations({ @MainActor in document.state }) where state != .loading {
            break
        }
        if case let .failed(reason) = document.state {
            workspace.closeDocument(id)
            throw ActionError.inventoryUnreadable(title: document.title, reason: reason)
        }
        return document
    }

    /// Applies an edit as one undo step and saves.
    @discardableResult
    func apply(_ edit: BrickLink.InventoryEdit, to document: InventoryDocument) async throws -> BrickLink.InventoryEdit.Result {
        let result = try document.apply(edit)
        if !result.isEmpty { await document.save() }
        return result
    }

    private func write(_ data: Data, to url: URL) async throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            _ = try await Task.detached { try FileCoordination.write(data, to: url) }.value
        } catch {
            throw ActionError.saveFailed(error.localizedDescription)
        }
    }
}

extension Workspace {
    /// The actions App Intents and the MCP server use.
    public var actions: WorkspaceActions { WorkspaceActions(workspace: self) }
}
