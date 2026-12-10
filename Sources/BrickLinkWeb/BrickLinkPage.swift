import Foundation
import WebKit

/// Loads bricklink.com pages in a hidden `WebPage`. Its catalog pages sit behind a bot challenge that needs
/// JavaScript, so plain `URLSession` requests get an empty challenge page; the web view solves it once per session
/// (cookies are shared by every page loaded through one `BrickLinkPage`) and a script reads the result out of the DOM.
@MainActor
public final class BrickLinkPage {
    public static let shared = BrickLinkPage()

    private let dataStore = WKWebsiteDataStore.nonPersistent()

    public init() {}

    /// Loads `url`, then runs `script` (a function body) every `interval` until it returns something other than
    /// `null`/`undefined`, or `attempts` run out (`nil`). The challenge reloads the page once solved, so the first
    /// runs often see the challenge.
    public func evaluate(_ url: URL, script: String, attempts: Int = 30, interval: Duration = .milliseconds(500)) async throws -> Any? {
        var configuration = WebPage.Configuration()
        configuration.websiteDataStore = dataStore
        let page = WebPage(configuration: configuration)
        for try await _ in page.load(URLRequest(url: url)) {}
        for _ in 0 ..< attempts {
            try Task.checkCancellation()
            if let value = try await page.callJavaScript(script), !(value is NSNull) { return value }
            try await Task.sleep(for: interval)
        }
        return nil
    }
}
