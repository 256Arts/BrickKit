import Foundation

extension BrickLink {
    public enum Condition: Hashable, Sendable, CaseIterable {
        case new, used
        /// A wanted list's "any condition" (BrickLink's `X`); other inventories don't use it.
        case any

        /// The conditions a lot can be set to (`any` is only what a wanted list says).
        public static let allCases: [Condition] = [.new, .used]
    }
}
