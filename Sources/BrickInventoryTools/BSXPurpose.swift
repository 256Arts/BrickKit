import BrickCore
import Foundation

extension BrickLink.Inventory {
    /// Library pickers only need the header of a purpose-tagged file. Older files need their
    /// lots for the same inference used when opening the inventory.
    public static func purpose(ofBSX data: Data) throws -> BrickLink.InventoryPurpose {
        let header = PurposeReader()
        let parser = XMLParser(data: data)
        parser.delegate = header
        parser.shouldResolveExternalEntities = false
        _ = parser.parse()
        if let purpose = header.purpose { return purpose }
        return try Self(bsx: data, catalog: nil).purpose
    }

    private final class PurposeReader: NSObject, XMLParserDelegate {
        var purpose: BrickLink.InventoryPurpose?
        var depth = 0

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            if depth == 0, !BrickLink.Inventory.bsxRootNames.contains(name) { return parser.abortParsing() }
            if depth == 1, name == "Inventory" {
                purpose = attributes["Purpose"].flatMap(BrickLink.InventoryPurpose.init(rawValue:))
                parser.abortParsing()
            }
            depth += 1
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            depth -= 1
        }
    }
}
