import BrickCore
import Foundation
import UniformTypeIdentifiers

extension BrickLink {
    /// The inventory files we open: `.bsx`, BrickLink XML, and CSV/TSV spreadsheets.
    public enum InventoryFileFormat: Sendable, Equatable {
        case bsx
        case brickLinkXML
        /// CSV/TSV: needs a column mapping (`CSV`).
        case delimitedText

        /// For file importers and drops.
        public static let contentTypes: [UTType] = [.bsx, .xml, .commaSeparatedText, .tabSeparatedText, .delimitedText, .plainText]

        /// The format of a file, from its extension; `nil` if it isn't a supported format.
        public init?(url: URL) {
            if url.pathExtension.lowercased() == "bsx" {
                self = .bsx
                return
            }
            guard let type = UTType(filenameExtension: url.pathExtension) else { return nil }
            if type.conforms(to: .xml) {
                self = .brickLinkXML
            } else if type.conforms(to: .delimitedText) || type.conforms(to: .plainText) {
                self = .delimitedText
            } else {
                return nil
            }
        }

        /// The format of pasted text: XML if it looks like markup, otherwise rows from a spreadsheet.
        public init(text: String) {
            let head = text.drop { $0.isWhitespace }.prefix(512)
            if head.hasPrefix("<") {
                self = head.contains("<BrickStoreXML") || head.contains("<BrickStockXML") ? .bsx : .brickLinkXML
            } else {
                self = .delimitedText
            }
        }
    }

    /// Reads the lots of a file. CSV/TSV columns are guessed from the header; to let the user map
    /// them, use `CSV` instead.
    public static func importInventory(_ data: Data, format: InventoryFileFormat, catalog: Catalog?) throws -> XMLImport {
        switch format {
        case .bsx:
            var report = ParseReport()
            let inventory = try Inventory(bsx: data, catalog: catalog, report: &report)
            return XMLImport(lots: inventory.lots, currencyCode: inventory.currencyCode, report: report, purpose: inventory.purpose)
        case .brickLinkXML:
            return try importXML(data, catalog: catalog)
        case .delimitedText:
            let (inventory, report) = CSV.inventory(from: data, catalog: catalog)
            return XMLImport(lots: inventory.lots, currencyCode: inventory.currencyCode, report: report, purpose: inventory.inferredPurpose)
        }
    }
}

extension UTType {
    /// `.bsx` inventory XML, declared as an imported type by the app.
    public static let bsx = UTType(importedAs: "de.brickforge.brickstore.bsx", conformingTo: .xml)
}
