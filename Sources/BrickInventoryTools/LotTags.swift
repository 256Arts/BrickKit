import BrickCore
import Foundation

/// Tags in free-text lot fields (remarks, comments): a comma-separated list such as storage locations
/// ("A01, B02"). Matching is by whole word and ignores case, so "box" is found in "sealed box" but "sal" is
/// not found in "for sale".
extension BrickLink.Lot {
    public static let tagSeparator = ", "

    /// The tags in `text`, trimmed, without empty ones.
    public static func tags(in text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// `text` with each tag of `tags` (comma-separated) appended unless it's already there; `nil` when
    /// nothing was added.
    public static func mergeTags(_ tags: String, into text: String) -> String? {
        var result = text.trimmingCharacters(in: .whitespaces)
        var added = false
        for tag in Self.tags(in: tags) where wordRanges(of: tag, in: result).isEmpty {
            result = result.isEmpty ? tag : result + tagSeparator + tag
            added = true
        }
        return added ? result : nil
    }

    /// `text` without whole-word occurrences of `tag`, with the separators and spaces they leave behind
    /// tidied up. Text without the tag comes back unchanged.
    public static func removeTag(_ tag: String, from text: String) -> String {
        let tag = tag.trimmingCharacters(in: .whitespaces)
        let ranges = wordRanges(of: tag, in: text)
        guard !tag.isEmpty, !ranges.isEmpty else { return text }
        var remaining = text
        for range in ranges.reversed() { remaining.removeSubrange(range) }
        return remaining.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
            .joined(separator: tagSeparator)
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

    /// The storage locations recorded as tags in the remarks.
    public var locations: [String] { Self.tags(in: remarks) }

    /// Renames a location tag in the remarks; returns whether the lot had it.
    @discardableResult
    public mutating func renameLocation(_ location: String, to newName: String) -> Bool {
        let ranges = Self.wordRanges(of: location, in: remarks)
        guard !location.isEmpty, !ranges.isEmpty else { return false }
        if newName.isEmpty {
            remarks = Self.removeTag(location, from: remarks)
        } else {
            for range in ranges.reversed() { remarks.replaceSubrange(range, with: newName) }
        }
        return true
    }

    /// Moves the lot from `source` (or from no particular location) to `destination`: drops `source`'s tag
    /// and adds `destination`'s. Returns whether the remarks changed.
    @discardableResult
    public mutating func moveLocation(from source: String?, to destination: String) -> Bool {
        let before = remarks
        if let source, source.caseInsensitiveCompare(destination) != .orderedSame {
            remarks = Self.removeTag(source, from: remarks)
        }
        if let merged = Self.mergeTags(destination, into: remarks) { remarks = merged }
        return remarks != before
    }
}
