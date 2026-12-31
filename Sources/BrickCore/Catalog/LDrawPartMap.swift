import Foundation

extension BrickLink {
    /// Which catalog part an LDraw part file is, from explicit mappings only (the optional `LDPT` section; see `Catalog.md`).
    ///
    /// A part that isn't listed is unknown. Don't look its LDraw id up in the catalog instead: equal or similar numbers are
    /// often different parts (LDraw 32064a is Rebrickable 32064c).
    public struct LDrawPartMap: Sendable, Equatable {
        /// The layout of the section, separate from `Catalog.version`.
        public static let version: UInt32 = 1

        public enum Status: UInt8, Sendable {
            /// Every mapping leads to the same BrickLink part.
            case brickLink = 1
            /// Known to Rebrickable, which has no BrickLink id for it. The catalog's id is Rebrickable's.
            case rebrickableOnly = 2
            /// The mappings lead to different parts.
            case ambiguous = 3
        }

        public enum IDSource: UInt8, Sendable {
            case brickLink = 1
            /// Rebrickable's own id, kept because it has no BrickLink mapping. Never send it to BrickLink.
            case rebrickable = 2
        }

        public struct Candidate: Sendable, Hashable {
            public struct Flags: OptionSet, Sendable, Hashable {
                public let rawValue: UInt8
                public init(rawValue: UInt8) { self.rawValue = rawValue }
                /// Rebrickable reads the LDraw id as this part.
                public static let ldrawImport = Flags(rawValue: 1)
                /// Rebrickable writes this part as the LDraw id.
                public static let ldrawExport = Flags(rawValue: 2)
                /// Rebrickable also reads the BrickLink id as this part. Without it, the BrickLink part covers several of Rebrickable's.
                public static let brickLinkImport = Flags(rawValue: 4)
                /// The catalog item with this id mixes a BrickLink part with an unrelated Rebrickable part that has the same id.
                public static let mixedItem = Flags(rawValue: 8)
            }

            /// The Rebrickable part both mappings go through.
            public var rebrickableID: String
            /// The id of the catalog's part (`Catalog.item(typeID: "P", id:)`).
            public var partID: String
            public var idSource: IDSource
            public var flags: Flags

            public init(rebrickableID: String, partID: String, idSource: IDSource, flags: Flags) {
                self.rebrickableID = rebrickableID
                self.partID = partID
                self.idSource = idSource
                self.flags = flags
            }
        }

        public struct Entry: Sendable, Equatable {
            /// Normalized (`LDrawPartMap.normalizedID`).
            public let ldrawID: String
            /// Sorted by Rebrickable id, then part id. Several can lead to the same part.
            public let candidates: [Candidate]
            public let status: Status

            public init(ldrawID: String, candidates: [Candidate]) {
                self.ldrawID = ldrawID
                self.candidates = candidates.sorted {
                    ($0.rebrickableID == $1.rebrickableID ? $0.partID : $0.rebrickableID).utf8
                        .lexicographicallyPrecedes(($0.rebrickableID == $1.rebrickableID ? $1.partID : $1.rebrickableID).utf8)
                }
                // The same id from different sources is a coincidence, not a match.
                let first = candidates.first
                status = if !candidates.allSatisfy({ $0.partID == first?.partID && $0.idSource == first?.idSource }) { .ambiguous }
                    else if first?.idSource == .brickLink { .brickLink } else { .rebrickableOnly }
            }

            /// The BrickLink part, only if there's exactly one.
            public var brickLinkID: String? { status == .brickLink ? candidates.first?.partID : nil }
            /// The catalog's part, whether its id is BrickLink's or Rebrickable's. `nil` if ambiguous.
            public var partID: String? { status == .ambiguous ? nil : candidates.first?.partID }
            /// The part Rebrickable reads the LDraw id as, also when others claim it: plain 3001 rather than its old mold, but
            /// also one arbitrary color or print of several. Good enough for a hint, not for an order.
            public var defaultCandidate: Candidate? {
                let imports = candidates.filter { $0.flags.contains(.ldrawImport) }
                return imports.count == 1 ? imports[0] : nil
            }
        }

        public let attribution: String
        /// SHA-256 (hex) of the `part_mappings.csv` it was made from.
        public let sourceSHA256: String
        /// Sorted by LDraw id bytes.
        public let entries: [Entry]
        private let indexes: [String: Int]

        /// - Parameter entries: One per LDraw id.
        public init(attribution: String, sourceSHA256: String, entries: [Entry]) {
            self.attribution = attribution
            self.sourceSHA256 = sourceSHA256
            self.entries = entries.sorted { $0.ldrawID.utf8.lexicographicallyPrecedes($1.ldrawID.utf8) }
            indexes = Dictionary(self.entries.enumerated().map { ($1.ldrawID, $0) }, uniquingKeysWith: { a, _ in a })
        }

        /// The entry for a part file, such as `3001`, `3001.dat` or `parts\3001.DAT`.
        public func entry(for name: String) -> Entry? {
            Self.normalizedID(name).flatMap { indexes[$0] }.map { entries[$0] }
        }

        /// `name` without surrounding whitespace, a leading `parts/` or a trailing `.dat`, in ASCII lowercase. Nothing else
        /// changes. `nil` for anything in another folder (`s/3001s01.dat`), which also excludes placeholders like `n/a`.
        public static func normalizedID(_ name: String) -> String? {
            var id = String(decoding: name.trimmingCharacters(in: .whitespacesAndNewlines).utf8.map {
                switch $0 {
                case UInt8(ascii: "A") ... UInt8(ascii: "Z"): $0 + 32
                case UInt8(ascii: "\\"): UInt8(ascii: "/")
                default: $0
                }
            }, as: UTF8.self)
            if id.hasPrefix("parts/") { id.removeFirst(6) }
            if id.hasSuffix(".dat") { id.removeLast(4) }
            return id.isEmpty || id.contains("/") ? nil : id
        }
    }
}

// MARK: - The LDPT section

extension BrickLink.LDrawPartMap {
    func write(to out: inout CatalogWriter.Buffer) {
        out.append(Self.version)
        out.append(attribution)
        out.append(sourceSHA256)
        out.append(UInt32(entries.count))
        for entry in entries {
            out.append(entry.ldrawID)
            out.append(entry.status.rawValue)
            out.append(UInt32(entry.candidates.count))
            for c in entry.candidates {
                out.append(c.rebrickableID); out.append(c.partID)
                out.append(c.idSource.rawValue); out.append(c.flags.rawValue)
            }
        }
    }

    /// `nil` if the section has a newer layout.
    init?(from r: inout CatalogReader) throws {
        func corrupt(_ why: String) -> BrickLink.CatalogError { .corrupt("LDPT \(why)") }
        guard try r.read(UInt32.self) == Self.version else { return nil }
        let attribution = try r.string(), sourceSHA256 = try r.string()
        var entries: [Entry] = []
        for _ in 0 ..< (try r.read(UInt32.self)) {
            let id = try r.string(), status = try r.read(UInt8.self)
            var candidates: [Candidate] = []
            for _ in 0 ..< (try r.read(UInt32.self)) {
                let rebrickableID = try r.string(), partID = try r.string()
                guard let source = IDSource(rawValue: try r.read()) else { throw corrupt("id source of \(id)") }
                candidates.append(.init(rebrickableID: rebrickableID, partID: partID, idSource: source, flags: .init(rawValue: try r.read())))
            }
            let entry = Entry(ldrawID: id, candidates: candidates)
            guard !candidates.isEmpty, entry.status.rawValue == status else { throw corrupt("status of \(id)") }
            if let last = entries.last, !last.ldrawID.utf8.lexicographicallyPrecedes(id.utf8) { throw corrupt("\(id) is out of order") }
            entries.append(entry)
        }
        self.init(attribution: attribution, sourceSHA256: sourceSHA256, entries: entries)
    }
}
