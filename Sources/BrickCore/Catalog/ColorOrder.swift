import Foundation

extension BrickLink {
    /// How a color picker lists colors.
    public enum ColorOrder: String, CaseIterable, Hashable, Sendable {
        /// Alphabetically.
        case name
        /// Around the color wheel, then grays from light to dark, then colors without a known shade.
        case hue
        /// Most used first.
        case popularity
    }
}

extension BrickLink.Color {
    /// Hue in degrees (0..<360, or -1 when there is none: grays, and colors without RGB), saturation and
    /// value (0...1).
    public var hsv: (hue: Double, saturation: Double, value: Double) {
        guard let rgb else { return (-1, 0, 0) }
        let r = Double(rgb.red) / 255, g = Double(rgb.green) / 255, b = Double(rgb.blue) / 255
        let high = max(r, g, b), low = min(r, g, b), spread = high - low
        let saturation = high == 0 ? 0 : spread / high
        guard spread > 0 else { return (-1, saturation, high) }
        var hue: Double
        switch high {
        case r: hue = (g - b) / spread
        case g: hue = 2 + (b - r) / spread
        default: hue = 4 + (r - g) / spread
        }
        hue *= 60
        if hue < 0 { hue += 360 }
        return (hue, saturation, high)
    }
}

extension Sequence<BrickLink.Color> {
    /// The colors in a color picker's `order`. Ties fall back to the BrickLink color id.
    public func sorted(by order: BrickLink.ColorOrder) -> [BrickLink.Color] {
        switch order {
        case .name:
            return sorted {
                let result = $0.name.localizedStandardCompare($1.name)
                return result == .orderedSame ? $0.id < $1.id : result == .orderedAscending
            }
        case .hue:
            // Sort keys once: (group, hue, darker later, id). Groups: chromatic, gray, no RGB.
            return map { color -> (BrickLink.Color, (Int, Double, Double, UInt32)) in
                let (hue, _, value) = color.hsv
                let group = color.rgb == nil ? 2 : hue < 0 ? 1 : 0
                return (color, (group, Swift.max(hue, 0), -value, color.id))
            }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
        case .popularity:
            return sorted { $0.popularity != $1.popularity ? $0.popularity > $1.popularity : $0.id < $1.id }
        }
    }
}

extension BrickLink.Item {
    /// The color a new lot of this item gets when `preferred` was asked for: "(Not Applicable)" for item types
    /// without colors; otherwise `preferred`, unless that's missing or itself "(Not Applicable)", in which case
    /// the item's default color (or its first known one).
    public func lotColor(preferring preferred: BrickLink.Color?) -> BrickLink.Color? {
        guard itemType?.hasColors == true else { return catalog.color(id: 0) }
        if let preferred, preferred.id != 0 { return preferred }
        return defaultColor ?? knownColorIndexes.first.map { catalog.colors[Int($0)] }
    }
}
