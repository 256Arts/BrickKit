import Foundation

extension BrickLink {
    /// Why a picture or price guide couldn't be fetched.
    public enum FetchError: Error, CustomStringConvertible, Equatable {
        /// The server answered with this HTTP status.
        case http(Int)
        /// The reply wasn't what was asked for.
        case invalidData(String)
        /// No price guide provider is set up (`PriceGuideCache.setProvider`).
        case noProvider
        /// The provider reported an error.
        case api(String)

        public var description: String {
            switch self {
            case let .http(status): "The server returned HTTP status \(status)."
            case let .invalidData(why): "Unexpected data: \(why)"
            case .noProvider: "No price guide source is set up."
            case let .api(message): message
            }
        }
    }
}
