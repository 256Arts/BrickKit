import Foundation

/// What assistants connected to the MCP server may do. Tools that need a permission that isn't granted aren't
/// listed, and calling one is refused.
public struct MCPPermissions: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// Search the catalog; read pictures and price guides.
    public static let catalogRead = MCPPermissions(rawValue: 1)
    /// List inventories and read their lots.
    public static let documentRead = MCPPermissions(rawValue: 2)
    /// Create, open, import and show inventories.
    public static let documentOpen = MCPPermissions(rawValue: 4)
    /// Add, change and remove lots.
    public static let documentEdit = MCPPermissions(rawValue: 8)
    /// Write files: save copies and export.
    public static let documentSave = MCPPermissions(rawValue: 16)

    public static let all: MCPPermissions = [.catalogRead, .documentRead, .documentOpen, .documentEdit, .documentSave]

    /// What the permission lets an assistant do, for refusals.
    var localizedName: String {
        switch self {
        case .catalogRead: String(localized: "Search the catalog and price guides")
        case .documentRead: String(localized: "Read inventories")
        case .documentOpen: String(localized: "Create, open and import inventories")
        case .documentEdit: String(localized: "Edit lots")
        case .documentSave: String(localized: "Save and export files")
        default: MCPPermissions.allSingle.filter(contains).map(\.localizedName).formatted(.list(type: .and))
        }
    }

    private static let allSingle: [MCPPermissions] = [.catalogRead, .documentRead, .documentOpen, .documentEdit, .documentSave]
}
