// Renders the Ghostty+ app icon (ghost + plus) and the plus-only comparison.
// Run from anywhere: swift images/icons/make_icon.swift
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

let charcoal = CGColor(srgbRed: 0.118, green: 0.125, blue: 0.137, alpha: 1)
let offWhite = CGColor(srgbRed: 0.949, green: 0.937, blue: 0.910, alpha: 1)
let amber = CGColor(srgbRed: 1.000, green: 0.702, blue: 0.247, alpha: 1)

// All geometry is in a 1024 canvas with a top-left origin; converted to CG's bottom-left origin.
func y(_ top: CGFloat) -> CGFloat { 1024 - top }

func plus(_ ctx: CGContext, center: CGPoint, half: CGFloat, thick: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let r = thick / 2
    p.addRoundedRect(in: CGRect(x: center.x - half, y: y(center.y) - r, width: half * 2, height: thick), cornerWidth: r, cornerHeight: r)
    p.addRoundedRect(in: CGRect(x: center.x - r, y: y(center.y) - half, width: thick, height: half * 2), cornerWidth: r, cornerHeight: r)
    return p
}

func ghost() -> CGPath {
    // Head: semicircle r=220 centred at (450, 470). Body down to y=680. Three scallops along the hem.
    let p = CGMutablePath()
    let cx: CGFloat = 450, top: CGFloat = 470, r: CGFloat = 220, hem: CGFloat = 680, s: CGFloat = 73.333
    p.move(to: CGPoint(x: cx - r, y: y(top)))
    p.addArc(center: CGPoint(x: cx, y: y(top)), radius: r, startAngle: .pi, endAngle: 0, clockwise: true)
    p.addLine(to: CGPoint(x: cx + r, y: y(hem)))
    for i in 0..<3 {
        let c = cx + r - s - CGFloat(i) * 2 * s
        p.addArc(center: CGPoint(x: c, y: y(hem)), radius: s, startAngle: 0, endAngle: .pi, clockwise: true)
    }
    p.closeSubpath()
    return p
}

// Draws the artwork on a 1024 canvas. `tile` adds the rounded charcoal square with the macOS margin.
func draw(_ ctx: CGContext, tile: Bool, withGhost: Bool, plusCenter: CGPoint, plusHalf: CGFloat, plusThick: CGFloat) {
    if tile {
        ctx.setFillColor(charcoal)
        ctx.addPath(CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185, cornerHeight: 185, transform: nil))
        ctx.fillPath()
    }
    if withGhost {
        ctx.setFillColor(offWhite)
        ctx.addPath(ghost())
        ctx.fillPath()
        // Eyes, cut out in the tile colour
        ctx.setFillColor(charcoal)
        for ex: CGFloat in [386, 514] {
            ctx.addPath(CGPath(roundedRect: CGRect(x: ex - 26, y: y(430) - 44, width: 52, height: 88), cornerWidth: 26, cornerHeight: 26, transform: nil))
        }
        ctx.fillPath()
    }
    let path = plus(ctx, center: plusCenter, half: plusHalf, thick: plusThick)
    // Charcoal knockout ring so the plus sits cleanly in front of the ghost
    ctx.setFillColor(charcoal); ctx.setStrokeColor(charcoal); ctx.setLineWidth(56)
    ctx.addPath(path); ctx.drawPath(using: .fillStroke)
    ctx.setFillColor(amber)
    ctx.addPath(path); ctx.fillPath()
}

func render(size: Int, tile: Bool, withGhost: Bool, plusCenter: CGPoint, plusHalf: CGFloat, plusThick: CGFloat) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    ctx.setAllowsAntialiasing(true)
    draw(ctx, tile: tile, withGhost: withGhost, plusCenter: plusCenter, plusHalf: plusHalf, plusThick: plusThick)
    return ctx.makeImage()!
}

func save(_ img: CGImage, _ path: String) {
    let url = repo.appendingPathComponent(path) as CFURL
    let dest = CGImageDestinationCreateWithURL(url, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    precondition(CGImageDestinationFinalize(dest), "failed to write \(path)")
    print("wrote \(path) (\(img.width)px)")
}

let plusMain = CGPoint(x: 735, y: 325)
let plusAlone = CGPoint(x: 512, y: 512)

// Preview variants
save(render(size: 1024, tile: true, withGhost: true, plusCenter: plusMain, plusHalf: 120, plusThick: 86), "images/icons/ghostty-plus.png")
save(render(size: 1024, tile: true, withGhost: false, plusCenter: plusAlone, plusHalf: 290, plusThick: 150), "images/icons/ghostty-plus-only.png")

// App icon imageset (tile with margins)
let set = "macos/Assets.xcassets/AppIconImage.imageset/"
save(render(size: 1024, tile: true, withGhost: true, plusCenter: plusMain, plusHalf: 120, plusThick: 86), set + "macOS-AppIcon-1024px.png")
save(render(size: 512, tile: true, withGhost: true, plusCenter: plusMain, plusHalf: 120, plusThick: 86), set + "macOS-AppIcon-512px.png")
save(render(size: 256, tile: true, withGhost: true, plusCenter: plusMain, plusHalf: 120, plusThick: 86), set + "macOS-AppIcon-256px-128pt@2x.png")

// Icon Composer layer: full-bleed, no tile and no margin (Icon Composer applies the mask and the charcoal fill)
save(render(size: 1024, tile: false, withGhost: true, plusCenter: plusMain, plusHalf: 120, plusThick: 86), "images/Ghostty.icon/Assets/ghostty-plus.png")
