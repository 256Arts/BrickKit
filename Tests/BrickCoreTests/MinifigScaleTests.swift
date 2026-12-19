import BrickCore
import Testing

struct MinifigScaleTests {
    @Test(arguments: MinifigScale.Preset.allCases)
    func realEditsKeepScale(_ preset: MinifigScale.Preset) {
        var scale = MinifigScale()
        scale.ratio = preset.rawValue
        scale.feet = 10
        #expect(abs(scale.meters - 3.048) < 1e-10)
        #expect(abs(scale.inches - 120 / preset.rawValue) < 1e-10)
        #expect(scale.ratio == preset.rawValue)
    }

    @Test func modelEditsChangeScale() {
        var scale = MinifigScale()
        #expect(scale.ratio == 40)
        #expect(scale.studs == 31.25)
        scale.studs = 12
        #expect(abs(scale.stackedBricks - 10) < 1e-10)
        scale.stackedBricks = 5
        #expect(abs(scale.centimeters - 4.8) < 1e-10)
        scale.centimeters = 20
        #expect(scale.ratio == 50)
        scale.inches = 10
        #expect(abs(scale.centimeters - 25.4) < 1e-10)
        #expect(scale.meters == 10)
    }

    @Test(arguments: [0.0, -1, .infinity, .nan])
    func invalidEditsKeepLastValues(_ value: Double) {
        var scale = MinifigScale()
        scale.meters = value
        scale.studs = value
        scale.ratio = value
        #expect(scale == MinifigScale())
    }
}
