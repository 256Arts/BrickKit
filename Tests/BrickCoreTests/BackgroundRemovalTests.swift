import BrickCore
import CoreGraphics
import Testing

@Test func transparentBorderPreservesEnclosedWhite() throws {
    let context = try #require(CGContext(data: nil, width: 9, height: 9, bitsPerComponent: 8, bytesPerRow: 36,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let bounds = CGRect(x: 0, y: 0, width: 9, height: 9)
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(bounds)
    context.setFillColor(gray: 0, alpha: 1)
    context.fill(bounds.insetBy(dx: 2, dy: 2))
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(bounds.insetBy(dx: 3, dy: 3))
    let original = try #require(context.makeImage())
    let result = try #require(BrickLink.Picture.removingWhiteBackground(from: original))
    context.clear(bounds)
    context.draw(result, in: bounds)
    let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    #expect(pixels[3] == 0)
    #expect(pixels[4 * 40 + 3] == 255)
    #expect(pixels[4 * 40] == 255)
}
