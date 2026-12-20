import BrickCore
import Foundation

/// Tags in free-text lot fields (remarks, comments): a list such as storage locations ("A01, B02"),
/// separated by a configurable separator (", " unless told otherwise). Matching is by whole word and ignores case, so "box" is found in "sealed box" but "sal" is
/// not found in "for sale".
extension BrickLink.Lot {
    /// What tags are joined with unless told otherwise.
    public static let tagSeparator = ", "

    /// The tags in `text`: split by `separator` (ignoring the whitespace around it; at any whitespace when the
    /// separator is only whitespace), trimmed, without empty ones.
    public static func tags(in text: String, separator: String = tagSeparator) -> [String] {
        splitTags(text, separator: separator).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func splitTags(_ text: String, separator: String) -> [Substring] {
        let trimmed = separator.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? text.split(whereSeparator: \.isWhitespace) : text.components(separatedBy: trimmed).map { Substring($0) }
    }

    /// `text` with each tag of `tags` (split and joined by `separator`) appended unless it's already there; `nil`
    /// when nothing was added.
    public static func mergeTags(_ tags: String, into text: String, separator: String = tagSeparator) -> String? {
        var result = text.trimmingCharacters(in: .whitespaces)
        var added = false
        for tag in Self.tags(in: tags, separator: separator) where wordRanges(of: tag, in: result).isEmpty {
            result = result.isEmpty ? tag : result + separator + tag
            added = true
        }
        return added ? result : nil
    }

    /// `text` without whole-word occurrences of `tag`, with the separators and spaces they leave behind
    /// tidied up. Text without the tag comes back unchanged.
    public static func removeTag(_ tag: String, from text: String, separator: String = tagSeparator) -> String {
        let tag = tag.trimmingCharacters(in: .whitespaces)
        let ranges = wordRanges(of: tag, in: text)
        guard !tag.isEmpty, !ranges.isEmpty else { return text }
        var remaining = text
        for range in ranges.reversed() { remaining.removeSubrange(range) }
        return splitTags(remaining, separator: separator)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: separator)
    }

    /// Ranges of `word` in `text` that aren't part of a longer word.
    static func wordRanges(of word: String, in text: String) -> [Range<String.Index>] {
        guard !word.isEmpty else { return [] }
        func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        var ranges: [Range<String.Index>] = []
        var start = text.startIndex
        while let range = text.range(of: word, options: .caseInsensitive, range: start ..< text.endIndex) {
            let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
            let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
            if !(before.map(isWordCharacter) ?? false) && !(after.map(isWordCharacter) ?? false) {
                ranges.append(range)
            }
            start = range.upperBound
        }
        return ranges
    }

    // MARK: Storage locations

    /// A collection lot is one physical pile. The entire remarks field names its location, even
    /// when the name contains a tag separator. An empty name means No Location.
    public var collectionLocation: String {
        get { remarks.trimmingCharacters(in: .whitespacesAndNewlines) }
        set { remarks = newValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    public func locations(for purpose: BrickLink.InventoryPurpose, separator: String = Self.tagSeparator) -> [String] {
        guard purpose == .collection else { return locations(separator: separator) }
        let location = collectionLocation
        return location.isEmpty ? [] : [location]
    }

    /// The storage locations recorded as tags in the remarks, without repeats.
    public func locations(separator: String = Self.tagSeparator) -> [String] {
        Self.tags(in: remarks, separator: separator).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// Renames one of the lot's locations in place ("" removes it). Renaming into a location the lot already has
    /// merges the two. Returns whether the lot had it.
    @discardableResult
    public mutating func renameLocation(_ location: String, to newName: String, separator: String = Self.tagSeparator) -> Bool {
        let current = locations(separator: separator)
        guard current.contains(location) else { return false }
        remarks = Self.joined(current.map { $0 == location ? newName : $0 }, separator: separator)
        return true
    }

    /// Moves the lot to `destination` ("" = none). From `source`: its place in the remarks is taken by the
    /// destination and the other locations stay. From `nil`, or a `source` the lot isn't in: out of all
    /// locations. Returns whether the remarks changed.
    @discardableResult
    public mutating func moveLocation(from source: String?, to destination: String, separator: String = Self.tagSeparator) -> Bool {
        let current = locations(separator: separator)
        let moved: [String]
        if let source, current.contains(source) {
            moved = current.map { $0 == source ? destination : $0 }
        } else {
            moved = [destination]
        }
        let new = Self.joined(moved, separator: separator)
        guard new != remarks else { return false }
        remarks = new
        return true
    }

    private static func joined(_ tags: [String], separator: String) -> String {
        tags.reduce(into: [String]()) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } }.joined(separator: separator)
    }
}
