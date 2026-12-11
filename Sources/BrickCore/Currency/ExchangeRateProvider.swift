import Foundation

/// A day's exchange rates: how many units of each currency one unit of `base` buys.
public struct ExchangeRateSnapshot: Codable, Equatable, Sendable {
    public var base: String
    public var rates: [String: Double]
    /// When the source published these rates.
    public var date: Date

    public init(base: String, rates: [String: Double], date: Date) {
        self.base = base
        self.rates = rates
        self.date = date
    }
}

/// A source of currency rates. Implementations live beside their data source; `ExchangeRateStore` consumes any of them.
public protocol ExchangeRateProvider: Sendable {
    /// Stable name for logs and the persisted file.
    var name: String { get }
    func fetch() async throws -> ExchangeRateSnapshot
}

public enum ExchangeRateError: LocalizedError, Sendable {
    case badResponse
    case noRates

    public var errorDescription: String? {
        switch self {
        case .badResponse: "The exchange rate server didn't respond properly."
        case .noRates: "The exchange rate data contained no usable rates."
        }
    }
}
