import Foundation

extension BrickLink {
    /// The color side of a resolved lot.
    public enum ColorChoice: Hashable, Sendable {
        /// Wanted lists and Build inventories only: any color will do. Never a store listing.
        case any
        /// A catalog color. Items without colors use the catalog's color 0 ("(Not Applicable)").
        case color(Color)

        public var color: Color? {
            if case let .color(color) = self { color } else { nil }
        }

        /// The BrickLink color id; 0 for `any`.
        public var id: UInt32 { color?.id ?? 0 }
    }

    /// An item and color exactly as a file or service named them, kept so something the catalog can't (yet)
    /// resolve survives a round trip.
    public struct RawReference: Hashable, Sendable {
        /// An unmatched external identifier must never be resolved as a BrickLink ID, even on reopen.
        public var sourceCatalog: String?
        public var itemTypeID: Character?
        public var itemID = ""
        public var itemName = ""
        public var itemTypeName = ""
        public var categoryID = Category.invalidID
        public var categoryName = ""
        /// `Color.invalidID` when the source didn't name a color.
        public var colorID = Color.invalidID
        public var colorName = ""

        public init() {}

        public init(itemTypeID: Character?, itemID: String, colorID: UInt32 = Color.invalidID) {
            self.itemTypeID = itemTypeID
            self.itemID = itemID
            self.colorID = colorID
        }

        /// Whether the source named a color at all, by id or by name.
        public var namesColor: Bool { colorID != Color.invalidID || !colorName.isEmpty }
    }

    /// What a lot refers to: a catalog item with a color decision, or whatever the source said when the
    /// catalog couldn't match it. A lot can't hold half of each.
    public enum Reference: Hashable, Sendable {
        case resolved(Item, ColorChoice)
        case unresolved(RawReference)

        public init() { self = .unresolved(RawReference()) }

        public var isResolved: Bool {
            if case .resolved = self { true } else { false }
        }

        public var item: Item? {
            if case let .resolved(item, _) = self { item } else { nil }
        }

        public var colorChoice: ColorChoice? {
            if case let .resolved(_, choice) = self { choice } else { nil }
        }

        public var color: Color? { colorChoice?.color }

        public var itemType: ItemType? { item?.itemType }
        public var category: Category? { item?.category }

        /// The reference as a source would state it.
        public var raw: RawReference {
            switch self {
            case let .unresolved(raw): return raw
            case let .resolved(item, choice):
                var raw = RawReference()
                raw.itemTypeID = item.itemTypeID
                raw.itemID = item.id
                raw.itemName = item.name
                raw.itemTypeName = item.itemType?.name ?? ""
                raw.categoryID = item.category?.id ?? Category.invalidID
                raw.categoryName = item.category?.name ?? ""
                if let color = choice.color { (raw.colorID, raw.colorName) = (color.id, color.name) }
                return raw
            }
        }
    }
}

extension BrickLink.Item {
    /// The color choice a lot of this item gets when its previous choice was `preferred`: colorless item
    /// types get color 0; a wanted lot's "any color" stays `any`; otherwise `preferred`, falling back to
    /// the item's default color.
    public func colorChoice(preferring preferred: BrickLink.ColorChoice?) -> BrickLink.ColorChoice? {
        guard itemType?.hasColors == true else { return catalog.color(id: 0).map { .color($0) } }
        if case .any = preferred { return .any }
        return lotColor(preferring: preferred?.color).map { .color($0) }
    }
}
