import BrickCore
import Foundation

extension BrickLink {
    /// Pages on bricklink.com the app opens in the browser.
    public enum WebPage {
        static let base = URL(string: "https://www.bricklink.com/")!

        /// Mass upload: paste inventory XML to add lots to the store.
        public static let inventoryUpload = page("invXML.asp")
        /// Mass update: paste inventory XML to change or delete store lots by lot id.
        public static let inventoryUpdate = page("invXML.asp#update")
        /// Wanted list upload.
        public static let wantedListUpload = page("wantedXML.asp")
        /// Request an inventory for a catalog item.
        public static let inventoryRequest = page("catalogInvAdd.asp")

        /// An order's details.
        public static func order(_ id: String) -> URL {
            page("orderDetail.asp?ID=\(id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id)")
        }

        /// Orders received (as the seller) or placed (as the buyer).
        public static func orderList(received: Bool) -> URL {
            page("orders.asp?viewType=\(received ? "I" : "O")")
        }

        /// The account's cart in one store.
        public static func cart(sellerID: Int) -> URL {
            page("v2/globalcart.page?sid=\(sellerID)")
        }

        /// A wanted list's editor.
        public static func wantedList(_ id: Int) -> URL {
            page("v2/wanted/edit.page?wantedMoreID=\(id)")
        }

        /// A store lot's details.
        public static func storeLot(_ lotID: UInt32) -> URL {
            page("inventory_detail.asp?invID=\(lotID)")
        }

        private static func page(_ path: String) -> URL {
            URL(string: path, relativeTo: base)!.absoluteURL
        }
    }

    /// Inventory XML for one of BrickLink's paste-in forms (mass upload, mass update, wanted list upload), with
    /// what it would change. The app shows the summary, copies `xml` (or each batch) and opens `page`.
    public struct Upload: Hashable, Sendable {
        /// Something the user should know before uploading.
        public enum Warning: Hashable, Sendable, CaseIterable {
            /// There's nothing to send.
            case noDifferences
            /// Lots that can't be updated because they have no store lot id; they need a mass upload.
            case lotsWithoutLotID
            /// Several lots share a store lot id, so their updates would overwrite each other.
            case duplicateLotIDs

            public var localizedDescription: String {
                switch self {
                case .noDifferences: String(localized: "Nothing has changed since the last upload.")
                case .lotsWithoutLotID: String(localized: "Some lots have no lot ID. Upload them as new lots instead.")
                case .duplicateLotIDs: String(localized: "Some lots share a lot ID. Only one of them will update the store lot.")
                }
            }
        }

        /// What an upload changes, in lots.
        public struct Changes: Hashable, Sendable {
            /// Lots the upload sends.
            public var lots = 0
            /// Lots whose quantity changes but stay listed.
            public var quantity = 0
            /// Lots whose quantity goes to zero (and aren't retained) or that are deleted.
            public var removals = 0
            /// Lots whose price, sale or tier prices change.
            public var price = 0
            /// Lots with any other change (condition, bulk, cost, retain, stockroom, remarks, description).
            public var otherFields = 0

            public init() {}
        }

        /// One batch of a large upload.
        public struct Batch: Hashable, Sendable {
            /// Positions in `items`.
            public var lots: Range<Int>
            public var xml: String
        }

        /// BrickLink's forms time out on large pastes; this many lots go through reliably.
        public static let defaultBatchSize = 1000

        /// One `<ITEM>` element per lot.
        public var items: [String]
        /// Where to paste the XML.
        public var page: URL
        public var warnings: [Warning]
        public var changes: Changes

        public init(items: [String], page: URL, warnings: [Warning] = [], changes: Changes = Changes()) {
            self.items = items
            self.page = page
            self.warnings = warnings
            self.changes = changes
        }

        /// Every item in one `INVENTORY` document.
        public var xml: String { BrickLink.inventoryXML(items) }

        /// The items split into documents of at most `size` lots; one batch when `size` is below 1.
        public func batches(of size: Int = defaultBatchSize) -> [Batch] {
            guard !items.isEmpty else { return [] }
            let size = size < 1 ? items.count : size
            return stride(from: 0, to: items.count, by: size).map { start in
                let lots = start ..< min(start + size, items.count)
                return Batch(lots: lots, xml: BrickLink.inventoryXML(items[lots]))
            }
        }
    }
}

extension BrickLink.Inventory {
    /// A mass update of the store lots changed or removed since the difference base (see `brickLinkUpdateXMLItems`).
    public func massUpdate(catalog: BrickLink.Catalog?) -> BrickLink.Upload {
        let items = brickLinkUpdateXMLItems(catalog: catalog)
        let quantityFields: Set<BrickLink.LotField> = [.quantity]
        let priceFields: Set<BrickLink.LotField> = [.price, .sale, .tierQ1, .tierP1, .tierQ2, .tierP2, .tierQ3, .tierP3]
        // An update can't change the item or color, so those don't count.
        let unsent: Set<BrickLink.LotField> = [.itemID, .color]

        var changes = BrickLink.Upload.Changes()
        var withoutLotID = false
        for row in rows() where row.lot.counts {
            guard row.lot.lotID != 0 else {
                withoutLotID = true
                continue
            }
            guard let base = row.base else { continue }
            if row.lot.quantity <= 0, !row.lot.retain {
                if base.quantity > 0 {
                    changes.lots += 1
                    changes.removals += 1
                }
                continue
            }
            let changed = Set(BrickLink.LotField.storeFields.filter(row.isChanged)).subtracting(unsent)
            guard !changed.isEmpty else { continue }
            changes.lots += 1
            if !changed.isDisjoint(with: quantityFields) { changes.quantity += 1 }
            if !changed.isDisjoint(with: priceFields) { changes.price += 1 }
            if !changed.subtracting(quantityFields).subtracting(priceFields).isEmpty { changes.otherFields += 1 }
        }
        let removed = removedStoreLots.count(where: \.counts)
        changes.lots += removed
        changes.removals += removed

        var warnings: [BrickLink.Upload.Warning] = []
        if items.isEmpty { warnings.append(.noDifferences) }
        if withoutLotID { warnings.append(.lotsWithoutLotID) }
        var seen = Set<UInt32>()
        if lots.contains(where: { $0.lotID != 0 && !seen.insert($0.lotID).inserted }) { warnings.append(.duplicateLotIDs) }
        return BrickLink.Upload(items: items, page: BrickLink.WebPage.inventoryUpdate, warnings: warnings, changes: changes)
    }

    /// A mass upload of every lot that can be listed, as new store lots.
    public func massUpload(catalog: BrickLink.Catalog?) -> BrickLink.Upload {
        Self.upload(lots.brickLinkXMLItems(catalog: catalog), page: BrickLink.WebPage.inventoryUpload)
    }

    /// A mass upload of the lots added since the difference base (they have no store lot to update).
    public func addedLotsUpload(catalog: BrickLink.Catalog?) -> BrickLink.Upload {
        Self.upload(addedLots.filter(\.counts).brickLinkXMLItems(catalog: catalog), page: BrickLink.WebPage.inventoryUpload)
    }

    /// A wanted list upload of every lot, into `wantedListID` (BrickLink's main wanted list when `nil`).
    public func wantedListUpload(wantedListID: Int? = nil) -> BrickLink.Upload {
        Self.upload(lots.wantedListXMLItems(wantedListID: wantedListID.map(String.init)), page: BrickLink.WebPage.wantedListUpload)
    }

    private static func upload(_ items: [String], page: URL) -> BrickLink.Upload {
        var changes = BrickLink.Upload.Changes()
        changes.lots = items.count
        return BrickLink.Upload(items: items, page: page, warnings: items.isEmpty ? [.noDifferences] : [], changes: changes)
    }
}

private extension BrickLink.Lot {
    /// Resolved and not excluded: the lots an upload counts.
    var counts: Bool { status != .exclude && reference.isResolved }
}
