import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Hearth app icon: a warm flame on an ember background. 1024×1024, opaque.
//
//   swift scripts/make-app-icon.swift Hearth/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png
//
//   swift scripts/make-app-icon.swift Hearth/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png
let size = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func c(_ r: Int, _ g: Int, _ b: Int) -> CGColor { CGColor(srgbRed: CGFloat(r)/255, green: CGFloat(g)/255, blue: CGFloat(b)/255, alpha: 1) }
let S = CGFloat(size)

// Background: deep ember, lighter towards the bottom where the fire sits.
let bg = CGGradient(colorsSpace: cs, colors: [c(43, 20, 16), c(110, 38, 22)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: S), end: CGPoint(x: 0, y: 0), options: [])

// Soft glow behind the flame.
let glow = CGGradient(colorsSpace: cs, colors: [c(242, 150, 60), CGColor(srgbRed: 242/255, green: 150/255, blue: 60/255, alpha: 0)] as CFArray, locations: [0, 1])!
ctx.saveGState()
ctx.setAlpha(0.55)
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: S/2, y: S*0.34), startRadius: 0,
                       endCenter: CGPoint(x: S/2, y: S*0.34), endRadius: S*0.46, options: [])
ctx.restoreGState()

// A flame: a teardrop with a curled tip. y grows upward in CoreGraphics.
func flame(cx: CGFloat, base: CGFloat, w: CGFloat, h: CGFloat) -> CGPath {
    let p = CGMutablePath()
    p.move(to: CGPoint(x: cx, y: base))
    p.addCurve(to: CGPoint(x: cx - w*0.5, y: base + h*0.38),
               control1: CGPoint(x: cx - w*0.36, y: base),
               control2: CGPoint(x: cx - w*0.5, y: base + h*0.16))
    p.addCurve(to: CGPoint(x: cx + w*0.06, y: base + h),
               control1: CGPoint(x: cx - w*0.5, y: base + h*0.66),
               control2: CGPoint(x: cx - w*0.1, y: base + h*0.8))
    p.addCurve(to: CGPoint(x: cx + w*0.5, y: base + h*0.38),
               control1: CGPoint(x: cx + w*0.16, y: base + h*0.72),
               control2: CGPoint(x: cx + w*0.5, y: base + h*0.66))
    p.addCurve(to: CGPoint(x: cx, y: base),
               control1: CGPoint(x: cx + w*0.5, y: base + h*0.16),
               control2: CGPoint(x: cx + w*0.36, y: base))
    p.closeSubpath()
    return p
}

func fill(_ path: CGPath, _ colors: [CGColor], from: CGFloat, to: CGFloat) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to), options: [])
    ctx.restoreGState()
}

let base = S*0.2
fill(flame(cx: S/2, base: base, w: S*0.5, h: S*0.62), [c(240, 100, 60), c(242, 177, 52)], from: base, to: base + S*0.62)
fill(flame(cx: S/2 + S*0.01, base: base, w: S*0.3, h: S*0.4), [c(242, 177, 52), c(255, 236, 170)], from: base, to: base + S*0.4)

// Hearth stones: a low arc under the fire.
ctx.setFillColor(c(60, 28, 20))
let stones = CGMutablePath()
stones.addRoundedRect(in: CGRect(x: S*0.2, y: S*0.12, width: S*0.6, height: S*0.1), cornerWidth: S*0.05, cornerHeight: S*0.05)
ctx.addPath(stones)
ctx.fillPath()

let image = ctx.makeImage()!
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
CGImageDestinationFinalize(dest)
print("wrote \(url.path)")
