import BrickCore
import Foundation

extension BrickLink {
    /// Rules for reading a storage address, independent of the separator between addresses on a lot.
    public struct ShelfLayout: Codable, Sendable, Equatable {
        public var automatic = true
        public var separators = "-./_ "
        public var splitLettersAndNumbers = true
        public var levels: [Int: Level] = [:]

        public init() {}

        public struct Level: Codable, Sendable, Equatable {
            public var down: Bool
            public var wrap: Int

            public init(down: Bool, wrap: Int) {
                self.down = down
                self.wrap = wrap
            }

            /// Row-major input for a grid, including a partial last row or column.
            public func rows<Element>(_ values: [Element]) -> [[Element]] {
                let span = max(1, wrap)
                if down {
                    return (0..<min(span, values.count)).map { row in
                        stride(from: row, to: values.count, by: span).map { values[$0] }
                    }
                }
                return stride(from: 0, to: values.count, by: span).map { Array(values[$0...].prefix(span)) }
            }
        }

        public subscript(depth: Int) -> Level {
            get { levels[depth] ?? Level(down: depth == 0, wrap: depth == 0 ? 6 : 4) }
            set { levels[depth] = newValue }
        }

        public func segments(of name: String) -> [String] {
            // Dots alone separate levels (1.2.3). Within a delimited address, a single
            // dot between digits is usually a fractional drawer (A-1.5).
            let decimal = automatic && name.count(where: { $0 == "." }) == 1
                && name.contains { !$0.isLetter && !$0.isNumber && $0 != "." }
            var result: [String] = []
            var part = ""
            for index in name.indices {
                let c = name[index]
                let fraction = decimal && c == "." && part.last?.isNumber == true
                    && name[name.index(after: index)...].first?.isNumber == true
                if automatic ? !c.isLetter && !c.isNumber && !fraction : separators.contains(c) {
                    if !part.isEmpty { result.append(part); part = "" }
                } else {
                    if splitLettersAndNumbers, let last = part.last,
                       (last.isLetter && c.isNumber) || (last.isNumber && c.isLetter) {
                        result.append(part)
                        part = ""
                    }
                    part.append(c)
                }
            }
            if !part.isEmpty { result.append(part) }
            return result.isEmpty ? [name] : result
        }
    }
}
