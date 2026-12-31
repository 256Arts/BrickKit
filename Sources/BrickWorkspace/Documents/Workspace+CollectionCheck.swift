import Foundation

extension Workspace {
    /// Downloaded library collections and external collections already open in this session.
    /// Don't open documents here: opening can fetch a cloud file or start catalog gap filling.
    public func localCollections() async -> [InventoryID] {
        await library.start()
        var choices: [InventoryID] = []
        let current = Set(library.items)
        libraryPurposes = libraryPurposes.filter { current.contains($0.key) }
        for item in library.items {
            if Task.isCancelled { return [] }
            if let document = openDocument(for: item.id), document.state == .ready {
                if document.purpose == .collection { choices.append(item.id) }
            } else if item.isDownloaded {
                if libraryPurposes[item] == nil || item.modificationDate == nil {
                    libraryPurposes[item] = try? await collectionPurpose(at: item.url)
                }
                if libraryPurposes[item] == .collection { choices.append(item.id) }
            }
        }
        for entry in recents.entries {
            let id = InventoryID.recent(entry.id)
            if let document = openDocument(for: id), document.state == .ready, document.purpose == .collection {
                choices.append(id)
            }
        }
        return choices
    }

    /// Recheck the chosen inventory's purpose, preferring in-memory stock (including unsaved edits).
    public func checkBuild(_ build: [BrickLink.Lot], against id: InventoryID) async throws -> BrickLink.CollectionCheck {
        if case .brickLink = id { throw UnavailableCollection() }
        if let document = openDocument(for: id) {
            guard document.state == .ready, document.purpose == .collection else { throw UnavailableCollection() }
            return await compare(build, with: document.inventory.lots)
        }
        guard case let .library(name) = id, let item = library.item(named: name), item.isDownloaded else {
            throw UnavailableCollection()
        }
        return try await compare(build, withFile: item.url, catalog: catalog.catalog)
    }
}

private struct UnavailableCollection: LocalizedError {
    var errorDescription: String? {
        String(localized: "This collection is no longer available on this device. Choose another collection.")
    }
}

@concurrent private func collectionPurpose(at url: URL) async throws -> BrickLink.InventoryPurpose {
    try BrickLink.Inventory.purpose(ofBSX: localFile(at: url).data)
}

/// A file may have been evicted since the last library update. Don't coordinate a read of a placeholder.
private func localFile(at url: URL) throws -> (data: Data, modified: Date?) {
    try Task.checkCancellation()
    var url = url
    url.removeAllCachedResourceValues()
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .ubiquitousItemDownloadingStatusKey])
    guard values.isRegularFile == true, values.ubiquitousItemDownloadingStatus != .notDownloaded else {
        throw UnavailableCollection()
    }
    return try FileCoordination.read(url)
}

@concurrent private func compare(_ build: [BrickLink.Lot], withFile url: URL,
                                 catalog: BrickLink.Catalog?) async throws -> BrickLink.CollectionCheck {
    let (data, modified) = try localFile(at: url)
    let inventory = try BrickLink.Inventory(bsx: data, catalog: catalog, creationDate: modified)
    guard inventory.purpose == .collection else { throw UnavailableCollection() }
    return BrickLink.CollectionCheck(build: build, collection: inventory.lots)
}

@concurrent private func compare(_ build: [BrickLink.Lot], with lots: [BrickLink.Lot]) async -> BrickLink.CollectionCheck {
    BrickLink.CollectionCheck(build: build, collection: lots)
}
