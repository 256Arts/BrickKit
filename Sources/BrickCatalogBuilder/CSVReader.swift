import Foundation

/// A small streaming CSV reader (RFC 4180 quoting) for Rebrickable's downloads.
struct CSVTable {
    let header: [String]
    private let url: URL

    init(contentsOf url: URL) throws {
        self.url = url
        var header: [String] = []
        try Self.scan(url) { fields in
            header = fields
            return false
        }
        self.header = header
    }

    func column(_ name: String) throws -> Int {
        guard let index = header.firstIndex(of: name) else { throw CatalogBuilder.BuildError.missing("column \(name) in \(url.lastPathComponent)") }
        return index
    }

    /// Calls `body` for every row after the header.
    func forEachRow(_ body: ([String]) -> Void) throws {
        var first = true
        try Self.scan(url) { fields in
            if first { first = false } else { body(fields) }
            return true
        }
    }

    /// Parses `url`, calling `row` per record until it returns `false`.
    private static func scan(_ url: URL, row: ([String]) -> Bool) throws {
        let data = try Data(contentsOf: url, options: .alwaysMapped)
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var fields: [String] = []
            var field: [UInt8] = []
            var quoted = false
            var wasQuoted = false
            var index = bytes.startIndex
            if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { index = 3 }
            func endField() {
                fields.append(String(decoding: field, as: UTF8.self))
                field.removeAll(keepingCapacity: true)
                wasQuoted = false
            }
            while index < bytes.endIndex {
                let byte = bytes[index]
                if quoted {
                    if byte == UInt8(ascii: "\"") {
                        if index + 1 < bytes.endIndex, bytes[index + 1] == UInt8(ascii: "\"") { field.append(byte); index += 1 } else { quoted = false }
                    } else {
                        field.append(byte)
                    }
                } else {
                    switch byte {
                    case UInt8(ascii: "\""): quoted = true; wasQuoted = true
                    case UInt8(ascii: ","): endField()
                    case UInt8(ascii: "\n"), UInt8(ascii: "\r"):
                        if byte == UInt8(ascii: "\r"), index + 1 < bytes.endIndex, bytes[index + 1] == UInt8(ascii: "\n") { index += 1 }
                        if !fields.isEmpty || !field.isEmpty || wasQuoted {
                            endField()
                            let keepGoing = row(fields)
                            fields.removeAll(keepingCapacity: true)
                            if !keepGoing { return }
                        }
                    default: field.append(byte)
                    }
                }
                index += 1
            }
            if !fields.isEmpty || !field.isEmpty { endField(); _ = row(fields) }
        }
    }
}
