/// Real-world edits preserve the scale. Model edits preserve the real-world length.
public struct MinifigScale: Sendable, Equatable {
    public enum Preset: Double, CaseIterable, Sendable {
        case trophyFig = 130
        case small = 45
        case minifig = 40
        case large = 32
    }

    public init() {}

    public var meters = 10.0 {
        didSet {
            if !isValid { meters = oldValue }
        }
    }

    public var ratio = Preset.minifig.rawValue {
        didSet {
            if !isValid { ratio = oldValue }
        }
    }

    private var isValid: Bool {
        meters > 0 && ratio > 0 && ratio.isFinite && modelMeters > 0 && feet.isFinite && studs.isFinite
    }

    private var modelMeters: Double {
        get { meters / ratio }
        set { ratio = meters / newValue }
    }

    public var feet: Double {
        get { meters / 0.3048 }
        set { meters = newValue * 0.3048 }
    }

    public var studs: Double {
        get { modelMeters / 0.008 }
        set { modelMeters = newValue * 0.008 }
    }

    public var stackedBricks: Double {
        get { modelMeters / 0.0096 }
        set { modelMeters = newValue * 0.0096 }
    }

    public var centimeters: Double {
        get { modelMeters * 100 }
        set { modelMeters = newValue / 100 }
    }

    public var inches: Double {
        get { modelMeters / 0.0254 }
        set { modelMeters = newValue * 0.0254 }
    }
}
