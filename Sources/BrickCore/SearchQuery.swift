import Foundation

extension BrickLink {
    /// Typed search text split into terms. Every search field uses it (the lot filter, the catalog browser),
    /// so they all read text the same way:
    ///
    /// - Words are separated by spaces. `"Quoted phrases"` keep theirs; an unclosed quote runs to the end.
    /// - A leading `-` leaves out what the rest matches: `-printed`, `-"with clip"`, `-color:red`.
    /// - `name:value` limits a term to one field, `name=value` asks for the field's whole value, and `<`, `<=`,
    ///   `>`, `>=` (or `≤`, `≥`) compare: `qty>5`, `year>=2010`. A space may follow the relation (`color: red`).
    /// - All terms have to match.
    ///
    /// Which names are fields is up to each search (`terms(fields:)`); any other `name:value` stays plain text.
    public struct SearchQuery: Hashable, Sendable {
        /// How a term's value relates to a field.
        public enum Relation: String, Hashable, Sendable, CaseIterable, Codable {
            /// `:`, and every plain-text term: the field contains the value (text) or equals it (numbers, choices).
            case matches = ":"
            /// `=`: the whole value.
            case equals = "="
            case less = "<"
            case lessOrEqual = "<="
            case greater = ">"
            case greaterOrEqual = ">="

            /// Whether `value` relates to `target` this way; `matches` and `equals` both mean equal.
            public func holds<T: Comparable>(_ value: T, _ target: T) -> Bool {
                switch self {
                case .matches, .equals: value == target
                case .less: value < target
                case .lessOrEqual: value <= target
                case .greater: value > target
                case .greaterOrEqual: value >= target
                }
            }

            /// Whether this relation orders values rather than matching them.
            public var isComparison: Bool { self != .matches && self != .equals }
        }

        /// One term. `field` is `nil` for plain text, which always `matches`.
        public struct Term<Field: Hashable & Sendable>: Hashable, Sendable {
            public var field: Field?
            public var relation: Relation
            public var value: String
            public var isExcluded: Bool

            public init(field: Field? = nil, relation: Relation = .matches, value: String, isExcluded: Bool = false) {
                self.field = field
                self.relation = field == nil ? .matches : relation
                self.value = value
                self.isExcluded = isExcluded
            }
        }

        /// The terms as typed; `field` is the name in front of the relation, spelled as typed.
        public let terms: [Term<String>]

        public init(_ text: String) {
            var scanner = Scanner(text)
            terms = scanner.terms()
        }

        /// The terms with field names looked up by `fields` (which gets the name as typed). A name it doesn't
        /// know turns its term back into plain text.
        public func terms<Field>(fields: (String) -> Field?) -> [Term<Field>] {
            terms.map { term in
                guard let name = term.field else { return Term(value: term.value, isExcluded: term.isExcluded) }
                if let field = fields(name) {
                    return Term(field: field, relation: term.relation, value: term.value, isExcluded: term.isExcluded)
                }
                return Term(value: name + term.relation.rawValue + term.value, isExcluded: term.isExcluded)
            }
        }

        /// `value` as it would be typed: quoted when it has spaces or quotes, or is empty.
        public static func quoted(_ value: String) -> String {
            let needsQuotes = value.isEmpty || value.contains { $0.isWhitespace || $0 == "\"" }
            return needsQuotes ? "\"" + value.replacing("\"", with: "") + "\"" : value
        }

        /// Field names: letters first, then letters, digits or underscores. Compare them with this.
        public static func normalizedName(_ name: some StringProtocol) -> String {
            String(name.lowercased().filter { $0.isLetter || $0.isNumber })
        }
    }
}

extension BrickLink.SearchQuery.Term: Codable where Field: Codable {}

// MARK: - Scanning

private struct Scanner {
    let characters: [Character]
    var position = 0

    init(_ text: String) { characters = Array(text) }

    var current: Character? { position < characters.count ? characters[position] : nil }

    func character(at offset: Int) -> Character? {
        position + offset < characters.count ? characters[position + offset] : nil
    }

    mutating func terms() -> [BrickLink.SearchQuery.Term<String>] {
        var result: [BrickLink.SearchQuery.Term<String>] = []
        while true {
            while let c = current, c.isWhitespace { position += 1 }
            guard let first = current else { return result }

            // "-" excludes when something other than another dash or a space follows.
            var isExcluded = false
            if first == "-", let next = character(at: 1), !next.isWhitespace, next != "-" {
                isExcluded = true
                position += 1
            }

            if let (name, relation) = fieldPrefix() {
                // "name: value" — the value may follow after spaces; nothing after it is an unfinished term.
                if current?.isWhitespace ?? false {
                    while let c = current, c.isWhitespace { position += 1 }
                }
                guard let (value, isQuoted) = word(), isQuoted || !value.isEmpty else { continue }
                result.append(.init(field: name, relation: relation, value: value, isExcluded: isExcluded))
                continue
            }

            guard let (value, _) = word(), !value.isEmpty else { continue }
            result.append(.init(value: value, isExcluded: isExcluded))
        }
    }

    /// A field name and relation at the current position (consumed), if there is one.
    mutating func fieldPrefix() -> (String, BrickLink.SearchQuery.Relation)? {
        guard let first = current, first.isLetter else { return nil }
        var end = position
        while end < characters.count, characters[end].isLetter || characters[end].isNumber || characters[end] == "_" { end += 1 }
        let relations: [(String, BrickLink.SearchQuery.Relation)] = [
            ("<=", .lessOrEqual), (">=", .greaterOrEqual), ("≤", .lessOrEqual), ("≥", .greaterOrEqual),
            ("<", .less), (">", .greater), ("=", .equals), (":", .matches),
        ]
        for (symbol, relation) in relations {
            let symbol = Array(symbol)
            guard end + symbol.count <= characters.count, Array(characters[end ..< end + symbol.count]) == symbol else { continue }
            let name = String(characters[position ..< end])
            position = end + symbol.count
            return (name, relation)
        }
        return nil
    }

    /// A word up to the next space, or a quoted phrase (spaces inside collapsed). `nil` at the end.
    mutating func word() -> (String, isQuoted: Bool)? {
        guard let first = current else { return nil }
        if first == "\"" {
            position += 1
            var phrase = ""
            while let c = current, c != "\"" {
                phrase.append(c)
                position += 1
            }
            if current == "\"" { position += 1 }
            let collapsed = phrase.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return (collapsed, true)
        }
        let start = position
        while let c = current, !c.isWhitespace { position += 1 }
        return (String(characters[start ..< position]), false)
    }
}
