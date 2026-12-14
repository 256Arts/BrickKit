import Foundation

extension WorkspaceActions {
    /// The catalog, once loaded.
    public func catalog() async throws -> BrickLink.Catalog {
        workspace.catalog.start()
        guard let catalog = await workspace.loadedCatalog() else { throw ActionError.catalogUnavailable }
        return catalog
    }

    /// Items by type letter and id (`P3001`, `S6020-1`), in the order given. Unknown ones are left out.
    public func catalogItems(_ typeAndIDs: [String]) async throws -> [BrickLink.Item] {
        let catalog = try await catalog()
        return typeAndIDs.compactMap { try? resolve(ItemReference(typeAndID: $0), in: catalog) }
    }

    /// Searches the catalog like the app's catalog browser. Exact id matches and part color codes come first.
    public func catalogQuery(_ query: CatalogQuery) async throws -> CatalogQueryResult {
        guard query.limit > 0 else { throw ActionError.invalidArgument(String(localized: "The limit must be positive.")) }
        guard let index = await workspace.catalogIndex() else { throw ActionError.catalogUnavailable }
        let catalog = index.catalog
        var itemQuery = BrickLink.ItemQuery(text: query.text, minYear: query.minYear, maxYear: query.maxYear,
                                            requiresInventory: query.requiresPartInventory)
        if let type = query.itemType { itemQuery.itemTypeIndex = try itemType(type, in: catalog).index }
        if let id = query.categoryID {
            guard let category = catalog.category(id: id) else {
                throw ActionError.invalidArgument(String(localized: "The catalog has no category \(id)."))
            }
            itemQuery.categoryIndex = category.index
        }
        if let color = query.color { itemQuery.colorIndex = try resolve(color, in: catalog).index }
        let search = await Task.detached(priority: .userInitiated) { index.search(itemQuery) }.value
        guard let search else { throw CancellationError() }
        let limit = min(query.limit, CatalogQuery.maximumLimit)
        let items = search.items.prefix(limit).map { item in
            CatalogItem(item, color: search.pccColorIndexes[item.index].map { catalog.colors[$0] })
        }
        return CatalogQueryResult(items: items, matchingItems: search.items.count)
    }

    /// The catalog's item types, and optionally its categories, colors and relationships.
    public func catalogSchema(categories: Bool = true, colors: Bool = true, relationships: Bool = true) async throws -> CatalogSchema {
        let catalog = try await catalog()
        let types = catalog.itemTypes.map { type in
            CatalogSchema.ItemType(id: String(type.id), name: type.name, hasColors: type.hasColors,
                                   hasPartInventories: type.hasInventories,
                                   categoryIDs: type.categoryIndexes.map { catalog.categories[Int($0)].id })
        }
        let colorTypes: [(BrickLink.ColorType, String)] = [
            (.solid, "solid"), (.transparent, "transparent"), (.chrome, "chrome"), (.metallic, "metallic"), (.pearl, "pearl"),
            (.satin, "satin"), (.milky, "milky"), (.glitter, "glitter"), (.speckle, "speckle"), (.modulex, "modulex"),
        ]
        return CatalogSchema(
            generated: catalog.generationDate, items: catalog.items.count, itemTypes: types,
            categories: categories ? catalog.categories.map { .init(id: $0.id, name: $0.name) } : nil,
            colors: colors ? catalog.colors.map { color in
                .init(id: color.id, name: color.name, rgb: color.rgb.map { $0.hexString().uppercased() },
                      types: colorTypes.filter { color.type.contains($0.0) }.map(\.1))
            } : nil,
            relationships: relationships ? catalog.relationships.map { .init(id: $0.id, name: $0.name, count: $0.count) } : nil)
    }

    /// The item's picture (PNG), in `color` or its default color.
    public func catalogPicture(_ reference: ItemReference, color: ColorReference? = nil) async throws -> Data {
        let catalog = try await catalog()
        let item = try resolve(reference, in: catalog)
        let color = try color.map { try resolve($0, in: catalog) }
        guard let picture = try await workspace.pictures.picture(for: item, color: color), let data = picture.data else {
            throw ActionError.pictureUnavailable(item: item.name)
        }
        return data
    }

    /// Price guides (in US dollars), fetched together. Each request gets its own result: one that fails, or isn't
    /// back within `timeout`, has an `error` instead of a price guide.
    public func priceGuides(_ requests: [PriceGuideRequest], timeout: Duration = .seconds(30)) async throws -> [PriceGuideResult] {
        let catalog = try await catalog()
        guard let cache = await workspace.priceGuides() else { throw ActionError.catalogUnavailable }
        var results: [PriceGuideResult] = []
        var keys: [Int: BrickLink.PriceGuide.Key] = [:]
        for (index, request) in requests.enumerated() {
            var result = PriceGuideResult(item: request.item)
            do {
                let item = try resolve(request.item, in: catalog)
                result.item = ItemReference(id: item.id, itemType: item.itemTypeID.map(String.init))
                result.itemName = item.name
                let color = try colorChoice(request.color, for: item, in: catalog).color
                result.colorID = color?.id
                result.colorName = color?.name
                guard let key = BrickLink.PriceGuide.Key(item: item, color: color) else { throw ActionError.itemNotFound(id: item.id, itemType: nil) }
                keys[index] = key
            } catch {
                result.error = error.localizedDescription
            }
            results.append(result)
        }

        let fetched = await withTaskGroup(of: (Int, Result<BrickLink.PriceGuide?, any Error>)?.self) { group in
            for (index, key) in keys {
                group.addTask {
                    do { return (index, .success(try await cache.priceGuide(for: key, urgent: true))) } catch { return (index, .failure(error)) }
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            var fetched: [Int: Result<BrickLink.PriceGuide?, any Error>] = [:]
            while fetched.count < keys.count, let next = await group.next(), let next {
                fetched[next.0] = next.1
            }
            group.cancelAll()
            return fetched
        }

        for index in keys.keys {
            switch fetched[index] {
            case let .success(guide?):
                results[index].priceGuide = guide.data
                results[index].lastUpdated = guide.lastUpdated
            case .success(nil):
                results[index].error = String(localized: "There’s no price guide for this item.")
            case let .failure(error):
                results[index].error = (error as? BrickLink.FetchError)?.description ?? error.localizedDescription
            case nil:
                results[index].error = String(localized: "The price guide didn’t arrive in time. Try again later.")
            }
        }
        return results
    }

    // MARK: Resolving

    /// The item `reference` names. Without a type, the first type with an item of that id wins.
    func resolve(_ reference: ItemReference, in catalog: BrickLink.Catalog) throws -> BrickLink.Item {
        let id = reference.id.trimmingCharacters(in: .whitespaces)
        let types: [BrickLink.ItemType]
        if let type = reference.itemType {
            guard let match = try? itemType(type, in: catalog) else {
                throw ActionError.itemNotFound(id: id, itemType: type)
            }
            types = [match]
        } else {
            types = catalog.itemTypes
            // "P3001": a type letter leading the id.
            if let letter = id.first, letter.isUppercase, id.count > 1, let type = catalog.itemType(id: letter),
               let item = catalog.item(typeID: type.id, id: String(id.dropFirst())) {
                return item
            }
        }
        for type in types {
            if let item = catalog.item(typeID: type.id, id: id) { return item }
            // Renamed items (the catalog's change log).
            if let item = catalog.resolution(of: BrickLink.RawReference(itemTypeID: type.id, itemID: id)).item { return item }
        }
        throw ActionError.itemNotFound(id: id, itemType: reference.itemType)
    }

    func resolve(_ reference: ColorReference, in catalog: BrickLink.Catalog) throws -> BrickLink.Color {
        switch reference {
        case let .id(id):
            if let color = catalog.color(id: id) { return color }
        case let .name(name):
            if let color = catalog.colors.first(where: { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
                return color
            }
        }
        throw ActionError.colorNotFound(reference.text)
    }

    /// The color a lot of `item` gets: colorless items get color 0, others the given color or the item's default.
    func colorChoice(_ reference: ColorReference?, for item: BrickLink.Item, in catalog: BrickLink.Catalog) throws -> BrickLink.ColorChoice {
        if item.itemType?.hasColors == true, let reference {
            return .color(try resolve(reference, in: catalog))
        }
        guard let choice = item.colorChoice(preferring: nil) else { throw ActionError.colorRequired(item: item.name) }
        return choice
    }

    /// An item type by letter (`P`) or name ("Part", "parts").
    func itemType(_ text: String, in catalog: BrickLink.Catalog) throws -> BrickLink.ItemType {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.count == 1, let letter = text.uppercased().first, let type = catalog.itemType(id: letter) { return type }
        if let type = catalog.itemTypes.first(where: { type in
            [type.name, type.name + "s"].contains { $0.compare(text, options: .caseInsensitive) == .orderedSame }
        }) {
            return type
        }
        throw ActionError.invalidArgument(String(localized: "The catalog has no item type “\(text)”."))
    }
}
