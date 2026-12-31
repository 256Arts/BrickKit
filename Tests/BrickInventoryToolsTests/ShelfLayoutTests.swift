import BrickCore
import BrickInventoryTools
import Testing

struct ShelfLayoutTests {
    @Test func addresses() {
        var layout = BrickLink.ShelfLayout()
        #expect(layout.segments(of: "B3") == ["B", "3"])
        #expect(layout.segments(of: "1.2.1") == ["1", "2", "1"])
        #expect(layout.segments(of: "A-1.5") == ["A", "1.5"])
        #expect(layout.segments(of: "AA02/B3") == ["AA", "02", "B", "3"])
        layout.automatic = false
        layout.separators = "/"
        layout.splitLettersAndNumbers = false
        #expect(layout.segments(of: "AA02/B3") == ["AA02", "B3"])
        #expect(layout.segments(of: "///") == ["///"])
    }

    @Test func wrapping() {
        let values = [1, 2, 3, 4, 5]
        var layout = BrickLink.ShelfLayout()
        layout[0] = .init(down: true, wrap: 3)
        layout[1] = .init(down: false, wrap: 2)
        #expect(layout[0].rows(values) == [[1, 4], [2, 5], [3]])
        #expect(layout[1].rows(values) == [[1, 2], [3, 4], [5]])
    }
}
