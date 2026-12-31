import CoreGraphics
import Testing
@testable import Ghostty

struct InlineMediaTests {
    @Test func transparentPixelsBecomeOpaqueWhite() throws {
        let context = try #require(CGContext(
            data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        #expect(InlineMedia.rgba(image) == [UInt8](repeating: 255, count: 8))
    }
}
