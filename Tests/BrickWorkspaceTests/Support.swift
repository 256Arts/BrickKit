import Foundation
import Testing
@testable import BrickWorkspace

func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
}

/// A catalog source that never has a catalog, so documents load without one.
struct NoCatalogSource: BrickLink.CatalogSource {
    func update(catalogAt fileURL: URL, force: Bool, session: URLSession) async throws -> BrickLink.CatalogUpdateResult {
        throw URLError(.notConnectedToInternet)
    }
}

/// An account service that answers from memory: a store inventory and orders with their lots.
actor StubAccountService: BrickLink.AccountService {
    var store = BrickLink.Inventory(lots: [], currencyCode: "USD")
    var orderList: [BrickLink.Order] = []
    var orderLots: [String: [BrickLink.Lot]] = [:]
    private var credential: String?

    init() {}

    nonisolated var features: BrickLink.AccountFeatures { [.storeInventory, .receivedOrders] }
    nonisolated var signInForm: BrickLink.SignInForm {
        .init(fields: [.init(id: "key", title: "Key")], instructions: "", helpTitle: "", helpURL: URL(string: "https://example.com")!)
    }

    nonisolated func credential(from values: [String: String]) throws -> String {
        guard let key = values["key"], !key.isEmpty else { throw BrickLink.AccountError.malformedCredentials }
        return key
    }

    func setCredential(_ credential: String?) { self.credential = credential }
    func authenticate() throws {
        guard credential != nil else { throw BrickLink.AccountError.notSignedIn }
        guard credential != "wrong" else { throw BrickLink.AccountError.authenticationFailed("wrong key") }
    }
    var isAuthenticated: Bool { credential != nil && credential != "wrong" }

    func setStore(_ inventory: BrickLink.Inventory) { store = inventory }
    func setOrders(_ orders: [BrickLink.Order], lots: [String: [BrickLink.Lot]] = [:]) {
        orderList = orders
        orderLots = lots
    }

    func storeInventory(catalog: BrickLink.Catalog?) throws -> BrickLink.XMLImport {
        try authenticate()
        return BrickLink.XMLImport(lots: store.lots, currencyCode: store.currencyCode, report: .init())
    }

    func orders(_ query: BrickLink.OrderQuery, catalog: BrickLink.Catalog?) throws -> [BrickLink.Order] {
        try authenticate()
        if case let .id(id) = query { return orderList.filter { $0.id == id } }
        return orderList
    }

    func inventory(for order: BrickLink.Order, catalog: BrickLink.Catalog?) throws
        -> (inventory: BrickLink.Inventory, report: BrickLink.ParseReport) {
        var inventory = BrickLink.Inventory(lots: orderLots[order.id] ?? [], currencyCode: order.currencyCode)
        inventory.orderID = order.id
        return (inventory, .init())
    }
}
