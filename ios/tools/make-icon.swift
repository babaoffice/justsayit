#!/usr/bin/env swift
// Draws the iOS app icon (1024 x 1024, opaque, full bleed: iOS rounds the corners itself) from the same geometry as the
// Mac mark (concept A, "wave to caret": app/Resources/Icon/concept-a.svg). Run:  swift tools/make-icon.swift App/Assets.xcassets/AppIcon.appiconset/icon-1024.png
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let out = CommandLine.arguments.dropFirst().first ?? "icon-1024.png"
let S: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
// noneSkipLast: no alpha channel (the App Store rejects icons with transparency).
guard let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fatalError("context") }
// y goes down, like the SVG
ctx.translateBy(x: 0, y: S); ctx.scaleBy(x: 1, y: -1)

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
  CGColor(colorSpace: cs, components: [CGFloat((hex >> 16) & 255) / 255, CGFloat((hex >> 8) & 255) / 255, CGFloat(hex & 255) / 255, a])!
}

let grad = CGGradient(colorsSpace: cs, colors: [rgb(0x3C84FF), rgb(0x0F5BFF), rgb(0x0636E0)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: S * 0.35, y: S), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
// soft top highlight
let hi = CGGradient(colorsSpace: cs, colors: [rgb(0xFFFFFF, 0.20), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(hi, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: S * 0.5), options: [])

// The mark's geometry is in a 824-unit body; the icon body is the whole canvas.
let k = S / 824
func capsule(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: CGColor, radius: CGFloat? = nil) {
  let r = CGRect(x: x * k, y: y * k, width: w * k, height: h * k)
  ctx.setFillColor(color)
  let rad = (radius ?? min(w, h) / 2) * k
  ctx.addPath(CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil))
  ctx.fillPath()
}
// Wave bars: x, y, height (all in body units); width 72. Slightly down-scaled around the centre so the mark has air.
ctx.saveGState()
ctx.translateBy(x: S / 2, y: S / 2); ctx.scaleBy(x: 0.86, y: 0.86); ctx.translateBy(x: -S / 2, y: -S / 2)
for b in [(139, 327, 170), (251, 247, 330), (363, 167, 490), (475, 267, 290)] as [(CGFloat, CGFloat, CGFloat)] {
  capsule(b.0, b.1, 72, b.2, rgb(0xFFFFFF))
}
// Green caret: stem 44 wide, serifs 124 wide.
capsule(573, 190, 124, 40, rgb(0x07CB6E))
capsule(613, 200, 44, 424, rgb(0x07CB6E), radius: 10)
capsule(573, 594, 124, 40, rgb(0x07CB6E))
ctx.restoreGState()

guard let img = ctx.makeImage(),
      let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.png.identifier as CFString, 1, nil)
else { fatalError("image") }
CGImageDestinationAddImage(dest, img, nil)
guard CGImageDestinationFinalize(dest) else { fatalError("write") }
print("wrote \(out)")
