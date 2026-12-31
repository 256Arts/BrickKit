import Foundation

/// BrickLink's part-out value of a set (catalogPOV.asp): the average of the last six months of sales of its parts, in
/// US dollars (the page prices in USD for signed-out visitors).
public enum PartOutValue {
    public enum Condition: String, Sendable {
        case new = "N", used = "U"
    }

    public enum FetchError: Error, LocalizedError, Equatable {
        case notFound
        case unreadable(String)

        public var errorDescription: String? {
            switch self {
            case .notFound: String(localized: "BrickLink shows no part-out value for this set.")
            case let .unreadable(text): String(localized: "BrickLink's part-out value couldn't be read (\(text)).")
            }
        }
    }

    /// `setNumber` like `10179-1` (a missing sequence means `-1`).
    public static func pageURL(setNumber: String, condition: Condition = .new, includeInstructions: Bool = true,
                               breakMinifigs: Bool = false) -> URL {
        let parts = setNumber.split(separator: "-", maxSplits: 1)
        var components = URLComponents(string: "https://www.bricklink.com/catalogPOV.asp")!
        components.queryItems = [
            URLQueryItem(name: "itemType", value: "S"),
            URLQueryItem(name: "itemNo", value: parts.first.map(String.init) ?? ""),
            URLQueryItem(name: "itemSeq", value: parts.count > 1 ? String(parts[1]) : "1"),
            URLQueryItem(name: "itemQty", value: "1"),
            URLQueryItem(name: "breakType", value: breakMinifigs ? "P" : "M"),
            URLQueryItem(name: "itemCondition", value: condition.rawValue),
            URLQueryItem(name: "incInstr", value: includeInstructions ? "Y" : "N"),
        ]
        return components.url!
    }

    /// The "Average of last 6 months Sales" text ("US $1,104.35"); `null` until the page renders it.
    static let script = """
    const value = document.querySelector('td p font[face="Tahoma,Arial"][size="3"] b');
    if (value) return value.firstChild ? value.firstChild.textContent : value.textContent;
    const text = document.body ? document.body.innerText : "";
    return text.includes("No Item(s) were found") ? "" : null;
    """

    /// Fetches the part-out value in USD.
    @MainActor
    public static func fetch(setNumber: String, condition: Condition = .new, page: BrickLinkPage = .shared) async throws -> Double {
        guard let text = try await page.evaluate(pageURL(setNumber: setNumber, condition: condition), script: script) as? String,
              !text.isEmpty else { throw FetchError.notFound }
        return try parse(text)
    }

    /// "US $1,104.35" → 1104.35.
    public static func parse(_ text: String) throws -> Double {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("US $"), let value = Double(trimmed.dropFirst(4).replacing(",", with: "")) else {
            throw FetchError.unreadable(trimmed)
        }
        return value
    }
}
