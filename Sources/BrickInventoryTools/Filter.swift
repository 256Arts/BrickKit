import BrickCore
import Foundation

extension BrickLink {
    /// One term of a lot filter, such as `color is blue`, `qty>5` or a plain word. A list of terms is read left to
    /// right, each joined to the next by its `combination`.
    public struct Filter: Hashable, Sendable {
        public enum Comparison: Hashable, Sendable, CaseIterable {
            case matches, doesNotMatch
            case `is`, isNot
            case less, lessEqual, greater, greaterEqual
            case startsWith, doesNotStartWith
            case endsWith, doesNotEndWith

            /// Negative tests must hold for every searched field, positive ones for any.
            var isNegative: Bool { [.doesNotMatch, .isNot, .doesNotStartWith, .doesNotEndWith].contains(self) }
        }

        public enum Combination: Hashable, Sendable {
            case and, or
        }

        /// The field to test; `nil` = the plain-text fields (`textFields`), or every field with `matchesAnyField`.
        public var field: LotField?
        /// Test every filterable field (`any:`), not just the plain-text ones.
        public var matchesAnyField: Bool
        public var comparison: Comparison
        public var expression: String
        /// How this term joins the next one.
        public var combination: Combination

        public init(field: LotField? = nil, matchesAnyField: Bool = false, comparison: Comparison = .matches,
                    expression: String, combination: Combination = .and) {
            self.field = field
            self.matchesAnyField = field == nil && matchesAnyField
            self.comparison = comparison
            self.expression = expression
            self.combination = combination
        }

        /// Fields a term without a field searches.
        public static let textFields: [LotField] = [.itemID, .description, .alternateIDs, .color, .remarks, .comments]

        /// Whether `row` passes all of `filters` (compiles them once; use `Matcher` for many rows).
        public static func matches(_ filters: [Filter], _ row: Inventory.Row) -> Bool {
            Matcher(filters).matches(row)
        }

        /// The term as filter text ("Color is "Light Gray"", "Quantity >= 5", "brick").
        public var label: String {
            let value = Syntax.quoted(expression)
            guard field != nil || matchesAnyField || comparison != .matches else { return value }
            return "\(field?.title ?? Syntax.anyFieldName) \(Syntax.spelling(of: comparison)) \(value)"
        }
    }
}

// MARK: - Matching

extension BrickLink.Filter {
    /// Filters compiled once into tests, then run against many rows.
    public struct Matcher {
        private typealias Test = (BrickLink.Inventory.Row) -> Bool
        private let steps: [(test: Test, joinNext: Combination)]

        public init(_ filters: [BrickLink.Filter]) {
            steps = filters.map { (Self.compile($0), $0.combination) }
        }

        /// Evaluates the terms left to right without precedence: `a and b or c` is `(a and b) or c`.
        /// No terms match everything.
        public func matches(_ row: BrickLink.Inventory.Row) -> Bool {
            guard let first = steps.first else { return true }
            var result = first.test(row)
            var join = first.joinNext
            for step in steps.dropFirst() {
                switch join {
                case .and: if result { result = step.test(row) }
                case .or: if !result { result = step.test(row) }
                }
                join = step.joinNext
            }
            return result
        }

        private static func compile(_ filter: BrickLink.Filter) -> Test {
            let fields: [BrickLink.LotField] = if let field = filter.field { [field] } else if filter.matchesAnyField {
                BrickLink.LotField.allCases.filter(\.isFilterable)
            } else {
                BrickLink.Filter.textFields
            }
            let tests = fields.map { FieldTest(field: $0, comparison: filter.comparison, expression: filter.expression).run }
            if tests.count == 1 { return tests[0] }
            return filter.comparison.isNegative
                ? { row in tests.allSatisfy { $0(row) } }
                : { row in tests.contains { $0(row) } }
        }
    }

    /// One comparison against one field, with the expression pre-parsed for the field's kind.
    struct FieldTest {
        let run: (BrickLink.Inventory.Row) -> Bool

        init(field: BrickLink.LotField, comparison: Comparison, expression: String) {
            let text = TextTest(comparison, expression)
            switch field.kind {
            case .picture:
                run = { _ in false }
            case .text:
                run = { text.run(field.text($0) ?? "") }
            case .enumeration:
                // Order comparisons use the position of the named choice; the rest compare names.
                let named = field.enumValues.first { $0.name.compare(expression, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
                if let order = Ordering(comparison), let target = named?.value {
                    run = { row in field.enumValue(row).map { order.holds(Double($0), Double(target)) } ?? false }
                } else {
                    run = { text.run(field.enumName($0) ?? "") }
                }
            case .integer, .currency, .weight:
                let wantsWhole = field.kind == .integer
                if let target = Self.number(expression, whole: wantsWhole), let order = Ordering(comparison) ?? Ordering(equality: comparison) {
                    run = { row in field.number(row).map { order.holds($0, target) } ?? false }
                } else if Ordering(comparison) != nil || Ordering(equality: comparison) != nil {
                    // "quantity < 2.5": not a value this field can hold.
                    run = { _ in comparison == .isNot }
                } else {
                    run = { text.run(field.searchText($0)) }
                }
            case .date:
                if let day = Self.day(expression), let order = Ordering(comparison) ?? Ordering(equality: comparison) {
                    run = { row in field.date(row).map { order.holds(Self.dayNumber($0), day) } ?? false }
                } else {
                    run = { text.run(field.displayText($0)) }
                }
            }
        }

        private static func number(_ string: String, whole: Bool) -> Double? {
            let trimmed = string.trimmingCharacters(in: .whitespaces)
            if whole { return Int(trimmed).map(Double.init) }
            if let value = Double(trimmed) { return value }
            return (try? Double(trimmed, format: .number))
        }

        /// Days since the reference date in the current calendar, so a date compares by calendar day.
        private static func dayNumber(_ date: Date) -> Double {
            let start = Calendar.current.startOfDay(for: date)
            return (start.timeIntervalSinceReferenceDate / 86_400).rounded()
        }

        private static func day(_ string: String) -> Double? {
            let trimmed = string.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            let iso = Date.ISO8601FormatStyle().year().month().day()
            if let date = try? iso.parse(trimmed) { return dayNumber(date) }
            for style in [Date.FormatStyle(date: .numeric, time: .omitted), .init(date: .abbreviated, time: .omitted),
                          .init(date: .long, time: .omitted)] {
                if let date = try? style.parse(trimmed) { return dayNumber(date) }
            }
            return nil
        }
    }

    /// A numeric relation between a value and the target.
    struct Ordering {
        let holds: (Double, Double) -> Bool

        /// Order comparisons only.
        init?(_ comparison: Comparison) {
            switch comparison {
            case .less: holds = { $0 < $1 }
            case .lessEqual: holds = { $0 <= $1 }
            case .greater: holds = { $0 > $1 }
            case .greaterEqual: holds = { $0 >= $1 }
            default: return nil
            }
        }

        /// `is`/`is not` as numeric (in)equality, tolerant of floating-point noise.
        init?(equality comparison: Comparison) {
            switch comparison {
            case .is: holds = { abs($0 - $1) < 0.000_001 }
            case .isNot: holds = { abs($0 - $1) >= 0.000_001 }
            default: return nil
            }
        }
    }

    /// A comparison of text, case- and diacritic-insensitive. `*`, `?` and `[…]` make `matches`/`is` (and their
    /// negations) a whole-text wildcard pattern.
    struct TextTest {
        let run: (String) -> Bool

        init(_ comparison: Comparison, _ expression: String) {
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            let pattern = Self.wildcardPattern(expression)
            switch comparison {
            case .matches, .doesNotMatch, .is, .isNot:
                let positive: (String) -> Bool
                if let pattern {
                    positive = { (try? pattern.wholeMatch(in: $0)) != nil }
                } else if comparison == .matches || comparison == .doesNotMatch {
                    positive = { $0.containsWordPrefix(expression) }
                } else {
                    positive = { $0.compare(expression, options: options) == .orderedSame }
                }
                let negate = comparison.isNegative
                run = { positive($0) != negate }
            case .startsWith, .doesNotStartWith:
                let negate = comparison.isNegative
                run = { ($0.range(of: expression, options: options.union(.anchored)) != nil) != negate }
            case .endsWith, .doesNotEndWith:
                let negate = comparison.isNegative
                run = { ($0.range(of: expression, options: options.union([.anchored, .backwards])) != nil) != negate }
            case .less: run = { $0.localizedStandardCompare(expression) == .orderedAscending }
            case .lessEqual: run = { $0.localizedStandardCompare(expression) != .orderedDescending }
            case .greater: run = { $0.localizedStandardCompare(expression) == .orderedDescending }
            case .greaterEqual: run = { $0.localizedStandardCompare(expression) != .orderedAscending }
            }
        }

        /// Translates a shell-style wildcard into a case-insensitive regex; `nil` if there's no wildcard.
        private static func wildcardPattern(_ wildcard: String) -> Regex<AnyRegexOutput>? {
            guard wildcard.contains(where: { "*?[".contains($0) }) else { return nil }
            var regex = ""
            var inClass = false
            var chars = wildcard.makeIterator()
            while let c = chars.next() {
                if inClass {
                    if c == "]" { regex += "]"; inClass = false } else if c == "\\" { regex += "\\\\" } else { regex.append(c) }
                    continue
                }
                switch c {
                case "*": regex += ".*"
                case "?": regex += "."
                case "[":
                    inClass = true
                    regex += "["
                    var lookahead = chars
                    if lookahead.next() == "!" { regex += "^"; chars = lookahead }
                default: regex += NSRegularExpression.escapedPattern(for: String(c))
                }
            }
            if inClass { return nil }
            return (try? Regex(regex))?.ignoresCase()
        }
    }
}

// MARK: - Parsing

extension BrickLink.Filter {
    /// Parses filter text: terms like `brick`, `color is blue`,
    /// `quantity >= 10` or the shorthand `color:blue` / `qty>5`, joined by `and`/`or`/`&&`/`||`.
    /// Field names are the column titles (spaces optional); comparisons default to "contains".
    ///
    /// Multi-word field names and comparisons ("is not") work
    /// unquoted, and terms without a combination are joined with "and".
    public static func parse(_ string: String) -> [BrickLink.Filter] {
        let words = Syntax.words(in: string)
        var filters: [BrickLink.Filter] = []
        var filter = BrickLink.Filter(expression: "")
        var hasTerm = false
        var quoted = false
        var i = 0

        func finish(_ combination: Combination) {
            filter.combination = combination
            // A field or comparison without text yet (still typing) doesn't filter.
            if !filter.expression.isEmpty || quoted { filters.append(filter) }
            filter = BrickLink.Filter(expression: "")
            hasTerm = false
            quoted = false
        }

        func isCombination(_ i: Int) -> Bool {
            i < words.count && !words[i].isQuoted && Syntax.combination(words[i].text) != nil
        }

        while i < words.count {
            if hasTerm {
                // A combination, or an implicit "and" before the next term.
                if isCombination(i) {
                    finish(Syntax.combination(words[i].text)!)
                    i += 1
                } else {
                    finish(.and)
                }
                continue
            }
            hasTerm = true
            if let shorthand = Syntax.splitShorthand(words[i]) {
                // FIELD:TEXT, FIELD>TEXT, or FIELD: TEXT
                filter.field = shorthand.field
                filter.matchesAnyField = shorthand.field == nil
                filter.comparison = shorthand.comparison
                i += 1
                if let value = shorthand.value {
                    filter.expression = value
                    continue
                }
            } else if let (field, length) = Syntax.field(at: i, in: words) {
                // FIELD [COMPARISON] TEXT
                filter.field = field
                filter.matchesAnyField = field == nil
                i += length
                if i < words.count, let (comparison, length) = Syntax.comparison(at: i, in: words) {
                    filter.comparison = comparison
                    i += length
                } else if i < words.count, !words[i].isQuoted,
                          let (comparison, rest) = Syntax.symbolPrefix(of: words[i].text), !rest.isEmpty {
                    filter.comparison = comparison
                    filter.expression = rest
                    i += 1
                    continue
                }
            }
            // TEXT (a combination right after a field means the text is still missing)
            if i < words.count, !(filter.field != nil && isCombination(i)) {
                filter.expression = words[i].text
                quoted = words[i].isQuoted
                i += 1
            }
        }
        finish(.and)
        return filters
    }

    /// The field's name in the `field:value` shorthand ("itemid").
    public static func shorthandName(_ field: BrickLink.LotField) -> String {
        Syntax.squashed(field.title)
    }

    /// Field names to suggest while typing `prefix` (the start of the last word).
    public static func fieldSuggestions(for prefix: String) -> [BrickLink.LotField] {
        let prefix = prefix.lowercased()
        guard !prefix.isEmpty else { return [] }
        return BrickLink.LotField.allCases.filter {
            $0.isFilterable && ($0.title.lowercased().hasPrefix(prefix) || Syntax.squashed($0.title).hasPrefix(prefix))
        }
    }

    enum Syntax {
        struct Word {
            var text: String
            var isQuoted: Bool
        }

        static var anyFieldName: String { String(localized: "Any") }

        /// Words: `"quoted"`, `'quoted'` or unquoted runs without spaces.
        static func words(in string: String) -> [Word] {
            let regex = /"([^"]*)"|'([^']*)'|(\S+)/
            return string.matches(of: regex).map { match in
                if let quoted = match.output.1 ?? match.output.2 { Word(text: String(quoted), isQuoted: true) } else {
                    Word(text: String(match.output.3 ?? ""), isQuoted: false)
                }
            }
        }

        static func quoted(_ string: String) -> String {
            string.isEmpty || string.contains(" ") ? "\"\(string)\"" : string
        }

        static func squashed(_ string: String) -> String {
            string.lowercased().filter { !$0.isWhitespace && $0 != "." }
        }


        // MARK: Spellings

        /// How each comparison can be written: phrases (one or more words) and symbols. The first phrase, or the
        /// first symbol for order comparisons, is how labels spell it.
        static var spellings: [(comparison: Comparison, phrases: [String], symbols: [String])] {
            [
                (.matches, [String(localized: "contains"), String(localized: "has"), String(localized: "includes")], ["~"]),
                (.doesNotMatch, [String(localized: "does not contain"), String(localized: "doesn't contain"),
                                 String(localized: "lacks")], ["!~"]),
                (.is, [String(localized: "is"), String(localized: "equals")], ["=", "=="]),
                (.isNot, [String(localized: "is not"), String(localized: "isn't")], ["!=", "≠", "<>"]),
                (.less, [String(localized: "less than"), String(localized: "below"), String(localized: "fewer than")], ["<"]),
                (.lessEqual, [String(localized: "at most")], ["<=", "≤"]),
                (.greater, [String(localized: "greater than"), String(localized: "more than"), String(localized: "above")], [">"]),
                (.greaterEqual, [String(localized: "at least")], [">=", "≥"]),
                (.startsWith, [String(localized: "starts with"), String(localized: "begins with")], ["^"]),
                (.doesNotStartWith, [String(localized: "does not start with"), String(localized: "doesn't start with"),
                                     String(localized: "does not begin with")], ["!^"]),
                (.endsWith, [String(localized: "ends with")], ["$"]),
                (.doesNotEndWith, [String(localized: "does not end with"), String(localized: "doesn't end with")], ["!$"]),
            ]
        }

        static func spelling(of comparison: Comparison) -> String {
            guard let entry = spellings.first(where: { $0.comparison == comparison }) else { return "" }
            return Ordering(comparison) != nil ? entry.symbols[0] : entry.phrases[0]
        }

        /// Extra names for fields, besides their squashed titles.
        static let fieldAliases: [String: BrickLink.LotField] = [
            "qty": .quantity, "id": .itemID, "description": .description, "desc": .description,
            "colour": .color, "cond": .condition, "type": .itemType, "remark": .remarks, "comment": .comments,
            "added": .dateAdded,
        ]

        /// The field a squashed name refers to: `.some(nil)` for "any", `nil` if none.
        static func lookUpField(_ squashedName: String) -> BrickLink.LotField?? {
            guard !squashedName.isEmpty else { return nil }
            if squashedName == squashed(anyFieldName) || squashedName == "any" { return .some(nil) }
            if let field = BrickLink.LotField.allCases.first(where: { $0.isFilterable && squashed($0.title) == squashedName }) {
                return field
            }
            return fieldAliases[squashedName].map { .some($0) }
        }

        static func combination(_ word: String) -> Combination? {
            switch word.lowercased() {
            case "and", "&", "&&", String(localized: "and").lowercased(): .and
            case "or", "|", "||", String(localized: "or").lowercased(): .or
            default: nil
            }
        }

        /// A field name starting at word `i` (up to four unquoted words, or one quoted word) and how many words it
        /// takes; the longest name wins. `(nil, n)` is "any".
        static func field(at i: Int, in words: [Word]) -> (BrickLink.LotField?, Int)? {
            if words[i].isQuoted {
                return lookUpField(squashed(words[i].text)).map { ($0, 1) }
            }
            var best: (BrickLink.LotField?, Int)?
            var name = ""
            for length in 1 ... 4 where i + length <= words.count {
                let word = words[i + length - 1]
                if word.isQuoted { break }
                name += squashed(word.text)
                if let field = lookUpField(name) { best = (field, length) }
            }
            return best
        }

        /// A comparison phrase or symbol filling whole unquoted words from word `i`, and how many words; longest wins.
        static func comparison(at i: Int, in words: [Word]) -> (Comparison, Int)? {
            var best: (Comparison, Int)?
            for entry in spellings {
                for written in entry.phrases + entry.symbols {
                    let parts = written.split(separator: " ")
                    guard i + parts.count <= words.count, parts.count > (best?.1 ?? 0) else { continue }
                    let matches = parts.indices.allSatisfy { k in
                        let word = words[i + k]
                        return !word.isQuoted && word.text.compare(parts[k], options: .caseInsensitive) == .orderedSame
                    }
                    if matches { best = (entry.comparison, parts.count) }
                }
            }
            return best
        }

        /// The longest comparison symbol `word` starts with, and the rest of the word.
        static func symbolPrefix(of word: String) -> (Comparison, String)? {
            var best: (Comparison, String)?
            for entry in spellings {
                for symbol in entry.symbols where word.hasPrefix(symbol) && symbol.count > (best.map { word.count - $0.1.count } ?? 0) {
                    best = (entry.comparison, String(word.dropFirst(symbol.count)))
                }
            }
            return best
        }

        /// The shorthand `field:value`, `field>value` or `field:` (value in the next word), where the field name is
        /// everything before the first character that isn't a letter, digit or period. `nil` if the word isn't
        /// shorthand.
        static func splitShorthand(_ word: Word) -> (field: BrickLink.LotField?, comparison: Comparison, value: String?)? {
            guard !word.isQuoted,
                  let cut = word.text.firstIndex(where: { !($0.isLetter || $0.isNumber || $0 == ".") }),
                  cut > word.text.startIndex,
                  let field = lookUpField(squashed(String(word.text[..<cut])))
            else { return nil }
            var rest = word.text[cut...]
            var comparison = Comparison.matches
            if rest.first == ":" {
                rest = rest.dropFirst()
                // "qty:>5" also works.
                if let (symbolic, after) = symbolPrefix(of: String(rest)) { comparison = symbolic; rest = Substring(after) }
            } else if let (symbolic, after) = symbolPrefix(of: String(rest)) {
                comparison = symbolic
                rest = Substring(after)
            } else {
                return nil
            }
            return (field, comparison, rest.isEmpty ? nil : String(rest))
        }
    }
}
