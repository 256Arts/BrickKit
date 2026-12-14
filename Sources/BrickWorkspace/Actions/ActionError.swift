import Foundation

/// Why a `WorkspaceActions` call failed, worded for people: App Intents show it as is, and the MCP server
/// passes it to the assistant.
public enum ActionError: LocalizedError, CustomLocalizedStringResourceConvertible, Hashable, Sendable {
    /// No inventory has this id or name.
    case inventoryNotFound(String)
    /// The inventory's file couldn't be read.
    case inventoryUnreadable(title: String, reason: String)
    /// The catalog has no such item. `itemType` is a type letter or name, when one was given.
    case itemNotFound(id: String, itemType: String?)
    /// The catalog has no color with this id or name.
    case colorNotFound(String)
    /// The item comes in colors, so a color is needed.
    case colorRequired(item: String)
    /// The catalog hasn't been downloaded (or can't be read).
    case catalogUnavailable
    /// The item has no parts list in the catalog.
    case noPartInventory(item: String)
    /// There's no lot at this index (as `lots(in:)` numbers them).
    case lotNotFound(index: Int)
    /// A value doesn't make sense, e.g. a negative page size or an unknown field.
    case invalidArgument(String)
    /// A file couldn't be imported.
    case importFailed(String)
    /// A file couldn't be written.
    case saveFailed(String)
    /// BrickLink has no picture of this item.
    case pictureUnavailable(item: String)

    public var localizedStringResource: LocalizedStringResource {
        switch self {
        case let .inventoryNotFound(name):
            "There’s no inventory “\(name)”."
        case let .inventoryUnreadable(title, reason):
            "“\(title)” can’t be opened: \(reason)"
        case let .itemNotFound(id, itemType?):
            "The catalog has no \(itemType) “\(id)”."
        case let .itemNotFound(id, nil):
            "The catalog has no item “\(id)”."
        case let .colorNotFound(color):
            "The catalog has no color “\(color)”."
        case let .colorRequired(item):
            "\(item) comes in several colors. Choose one."
        case .catalogUnavailable:
            "The catalog isn’t available yet. Check the internet connection and try again."
        case let .noPartInventory(item):
            "The catalog doesn’t list the parts of \(item)."
        case let .lotNotFound(index):
            "There’s no lot at index \(index)."
        case let .invalidArgument(message):
            "\(message)"
        case let .importFailed(reason):
            "The file can’t be imported: \(reason)"
        case let .saveFailed(reason):
            "The file can’t be saved: \(reason)"
        case let .pictureUnavailable(item):
            "There’s no picture of \(item)."
        }
    }

    public var errorDescription: String? { String(localized: localizedStringResource) }
}
