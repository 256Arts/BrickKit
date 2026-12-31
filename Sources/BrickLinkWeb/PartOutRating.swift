import Foundation

extension PartOutValue {
    /// Brick Deals' value score. Both prices must be in the same currency. Brickset gives us only
    /// the release year, so use calendar years for the launch adjustment and retirement bonus.
    public static func rating(value: Double, price: Double, releaseYear: Int?, now: Date = .now) -> Double? {
        guard value.isFinite, value >= 0, price.isFinite, price > 0 else { return nil }
        let year = Calendar(identifier: .gregorian).component(.year, from: now)
        let isNew = releaseYear.map { $0 >= year } ?? false
        let couldRetire = releaseYear.map { $0 <= year - 2 } ?? false
        let predicted = isNew ? value * 0.85 : value
        return min(predicted / price, 2.5) / 2.5 + (couldRetire ? 0.04 : 0)
    }
}
