#!/usr/bin/env swift
// Generate a small library of stylized "camera view" PNGs that stand in
// for real footage in marketing screenshots. The goal is a clean,
// privacy-respecting alternative to publishing blurred captures: each
// PNG looks plausibly like a security-camera still (porch, driveway,
// backyard, garage, side gate, package porch), but is 100% procedural
// CoreGraphics — no stock-photo licensing, no AI-generation tooling
// required to build.
//
// Output: docs/assets/stock-cameras/{slug}.png at 1280×720 (16:9).
//
// To use in screenshots:
//   1. Run this script. PNGs land in docs/assets/stock-cameras/.
//   2. Either capture a fresh raw screenshot of the app and run
//      Scripts/composite-screenshot.sh to overlay these into the tile
//      regions, or let make-placeholder-screenshots.swift build a
//      ready-to-publish placeholder that already embeds them.
//
// With --demo it draws the footage for the app's demo home instead: four
// 12-second videos that loop, and a still of each, in Resources/DemoHome.
// Commit them. The encoder writes different bytes on every run, so builds
// don't draw them.
//
// Style: flat layered illustration with soft gradients and a faint
// security-camera tint (slight cool cast + bottom-right timestamp).

import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import CoreText
import VideoToolbox

let W: CGFloat = 1280
let H: CGFloat = 720

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0])
    .resolvingSymlinksInPath()
let repoRoot = scriptURL.deletingLastPathComponent().deletingLastPathComponent()
let isDemo = CommandLine.arguments.contains("--demo")
let outDir = repoRoot.appendingPathComponent(isDemo ? "Resources/DemoHome" : "docs/assets/stock-cameras")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

let space = CGColorSpaceCreateDeviceRGB()

// MARK: - Helpers

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}

func newContext() -> CGContext {
    CGContext(
        data: nil, width: Int(W), height: Int(H), bitsPerComponent: 8,
        bytesPerRow: Int(W) * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
}

/// Draw a linear gradient, optionally clipped to a rect so it doesn't
/// bleed into other scene layers. The default (no clip) confines the
/// gradient to the band between `from` and `to` — passing
/// `extendEnds: true` matches the old "drawsBeforeStartLocation +
/// drawsAfterEndLocation" behavior for full-canvas backdrops.
func fillGradient(
    _ ctx: CGContext,
    colors: [CGColor],
    locations: [CGFloat],
    from: CGPoint,
    to: CGPoint,
    clipTo clipRect: CGRect? = nil,
    extendEnds: Bool = false
) {
    let grad = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
    let opts: CGGradientDrawingOptions = extendEnds
        ? [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        : []
    ctx.saveGState()
    if let clipRect {
        ctx.clip(to: clipRect)
    }
    ctx.drawLinearGradient(grad, start: from, end: to, options: opts)
    ctx.restoreGState()
}

func rect(_ ctx: CGContext, _ r: CGRect, _ c: CGColor) {
    ctx.setFillColor(c)
    ctx.fill(r)
}

func roundedRect(_ ctx: CGContext, _ r: CGRect, radius: CGFloat, _ c: CGColor) {
    let path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.addPath(path)
    ctx.setFillColor(c)
    ctx.fillPath()
}

func drawText(_ ctx: CGContext, _ string: String, fontSize: CGFloat, weight: CGFloat = 0, at point: CGPoint, color textColor: CGColor) {
    let traits: [CFString: Any] = [kCTFontWeightTrait: weight]
    let attrs: [CFString: Any] = [
        kCTFontTraitsAttribute: traits,
        kCTFontFamilyNameAttribute: "Helvetica Neue",
    ]
    let descriptor = CTFontDescriptorCreateWithAttributes(attrs as CFDictionary)
    let font = CTFontCreateWithFontDescriptor(descriptor, fontSize, nil)
    let lineAttrs: [CFString: Any] = [
        kCTFontAttributeName: font,
        kCTForegroundColorAttributeName: textColor,
    ]
    let attr = CFAttributedStringCreate(nil, string as CFString, lineAttrs as CFDictionary)!
    let line = CTLineCreateWithAttributedString(attr)
    ctx.textPosition = point
    CTLineDraw(line, ctx)
}

/// Common chrome applied to every camera scene: subtle vignette, a tiny
/// "REC" dot, and a timestamp in the bottom-right corner. Makes the
/// images read as "security camera capture" at a glance. A demo video says
/// DEMO instead: the app shows the name, and the time would be wrong.
func applyCameraChrome(_ ctx: CGContext, timestamp: String, label: String) {
    // Vignette.
    let vignette = CGGradient(
        colorsSpace: space,
        colors: [color(0, 0, 0, 0), color(0, 0, 0, 0.55)] as CFArray,
        locations: [0.55, 1]
    )!
    ctx.drawRadialGradient(
        vignette,
        startCenter: CGPoint(x: W / 2, y: H / 2), startRadius: 0,
        endCenter: CGPoint(x: W / 2, y: H / 2), endRadius: max(W, H) * 0.7,
        options: []
    )

    if isDemo {
        // Below the app's name badge, which covers the corner of a grid tile.
        // The shadow keeps it readable on a light wall.
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 10, color: color(0, 0, 0, 0.8))
        drawText(ctx, "DEMO", fontSize: 40, weight: 0.4, at: CGPoint(x: 36, y: H - 140), color: color(1, 1, 1, 0.9))
        ctx.restoreGState()
    } else {
        // REC dot + label top-left.
        ctx.setFillColor(color(0.96, 0.22, 0.20))
        ctx.addArc(center: CGPoint(x: 36, y: H - 36), radius: 7, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.fillPath()
        drawText(ctx, "REC", fontSize: 18, weight: 0.4, at: CGPoint(x: 54, y: H - 44), color: color(1, 1, 1, 0.9))
        drawText(ctx, label.uppercased(), fontSize: 14, weight: 0.2, at: CGPoint(x: 54, y: H - 64), color: color(1, 1, 1, 0.65))

        // Timestamp bottom-right.
        drawText(ctx, timestamp, fontSize: 18, weight: 0.4, at: CGPoint(x: W - 230, y: 28), color: color(1, 1, 1, 0.85))
    }

    // Faint scan line to evoke video.
    ctx.setFillColor(color(1, 1, 1, 0.03))
    for y in stride(from: CGFloat(0), to: H, by: 4) {
        ctx.fill(CGRect(x: 0, y: y, width: W, height: 1))
    }
}

func writeImage(_ ctx: CGContext, to url: URL, as type: UTType) {
    guard let image = ctx.makeImage() else { return }
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

// MARK: - Scene builders
//
// Each function paints one scene to the supplied context. CoreGraphics
// uses a bottom-left origin (y grows upward), which makes "ground" and
// "sky" math straightforward but is worth remembering when reading
// coordinates below.

func drawFrontPorch(_ ctx: CGContext) {
    // Sky → wall gradient (full canvas backdrop).
    fillGradient(ctx,
        colors: [color(0.82, 0.78, 0.70), color(0.55, 0.48, 0.40)],
        locations: [0, 1],
        from: CGPoint(x: 0, y: H), to: CGPoint(x: 0, y: 0),
        extendEnds: true)
    // Wood porch floor.
    rect(ctx, CGRect(x: 0, y: 0, width: W, height: H * 0.30), color(0.32, 0.22, 0.14))
    for i in 0..<8 {
        let y = H * 0.30 - CGFloat(i) * (H * 0.30 / 8)
        ctx.setStrokeColor(color(0, 0, 0, 0.18))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: 0, y: y))
        ctx.addLine(to: CGPoint(x: W, y: y))
        ctx.strokePath()
    }
    // Doormat.
    roundedRect(ctx, CGRect(x: W / 2 - 180, y: H * 0.30 - 14, width: 360, height: 50), radius: 4, color(0.18, 0.12, 0.08))
    // Door frame.
    let doorX = W * 0.34, doorW = W * 0.32
    rect(ctx, CGRect(x: doorX - 18, y: H * 0.30, width: doorW + 36, height: H * 0.66), color(0.92, 0.88, 0.80))
    // Door.
    let doorRect = CGRect(x: doorX, y: H * 0.30, width: doorW, height: H * 0.60)
    rect(ctx, doorRect, color(0.20, 0.34, 0.42))
    // Door panels.
    for col in 0..<2 {
        for row in 0..<3 {
            let pw = doorW * 0.36
            let ph = H * 0.13
            let px = doorX + doorW * 0.12 + CGFloat(col) * (doorW * 0.44)
            let py = H * 0.34 + CGFloat(row) * (H * 0.16)
            roundedRect(ctx, CGRect(x: px, y: py, width: pw, height: ph), radius: 4, color(0.16, 0.28, 0.36))
        }
    }
    // Door knob.
    ctx.setFillColor(color(0.85, 0.72, 0.40))
    ctx.addArc(center: CGPoint(x: doorX + doorW - 30, y: H * 0.30 + H * 0.30), radius: 8, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.fillPath()
    // The visitor in the demo video brings the only package.
    if isDemo { return }
    // Small package on the doormat.
    roundedRect(ctx, CGRect(x: W / 2 - 60, y: H * 0.30 + 8, width: 120, height: 70), radius: 4, color(0.78, 0.66, 0.48))
    ctx.setStrokeColor(color(0.6, 0.5, 0.35))
    ctx.setLineWidth(2)
    ctx.move(to: CGPoint(x: W / 2, y: H * 0.30 + 8))
    ctx.addLine(to: CGPoint(x: W / 2, y: H * 0.30 + 78))
    ctx.strokePath()
}

func drawDriveway(_ ctx: CGContext) {
    // Twilight sky (full canvas backdrop).
    fillGradient(ctx,
        colors: [color(0.95, 0.62, 0.40), color(0.30, 0.32, 0.48), color(0.12, 0.14, 0.24)],
        locations: [0, 0.55, 1],
        from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: H),
        extendEnds: true)
    // Distant ridge.
    ctx.setFillColor(color(0.18, 0.16, 0.22))
    ctx.move(to: CGPoint(x: 0, y: H * 0.42))
    ctx.addLine(to: CGPoint(x: W * 0.18, y: H * 0.48))
    ctx.addLine(to: CGPoint(x: W * 0.35, y: H * 0.44))
    ctx.addLine(to: CGPoint(x: W * 0.58, y: H * 0.50))
    ctx.addLine(to: CGPoint(x: W * 0.82, y: H * 0.46))
    ctx.addLine(to: CGPoint(x: W, y: H * 0.50))
    ctx.addLine(to: CGPoint(x: W, y: H * 0.42))
    ctx.closePath()
    ctx.fillPath()
    // Driveway tarmac, vanishing-point perspective.
    ctx.setFillColor(color(0.18, 0.18, 0.20))
    ctx.move(to: CGPoint(x: W * 0.30, y: H * 0.42))
    ctx.addLine(to: CGPoint(x: W * 0.70, y: H * 0.42))
    ctx.addLine(to: CGPoint(x: W * 1.10, y: 0))
    ctx.addLine(to: CGPoint(x: W * -0.10, y: 0))
    ctx.closePath()
    ctx.fillPath()
    // Dashed center line.
    ctx.setStrokeColor(color(0.92, 0.88, 0.70, 0.7))
    ctx.setLineWidth(6)
    ctx.setLineDash(phase: 0, lengths: [24, 18])
    ctx.move(to: CGPoint(x: W * 0.50, y: H * 0.42))
    ctx.addLine(to: CGPoint(x: W * 0.50, y: 0))
    ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])
    // Garage in the distance.
    let garageX = W * 0.34, garageY = H * 0.40, garageW = W * 0.32, garageH = H * 0.18
    rect(ctx, CGRect(x: garageX, y: garageY, width: garageW, height: garageH), color(0.78, 0.74, 0.68))
    rect(ctx, CGRect(x: garageX + 10, y: garageY + 10, width: garageW - 20, height: garageH - 28), color(0.20, 0.20, 0.22))
    // Garage door panels.
    for i in 0..<4 {
        let y = garageY + 16 + CGFloat(i) * ((garageH - 30) / 4)
        ctx.setStrokeColor(color(0, 0, 0, 0.3))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: garageX + 12, y: y))
        ctx.addLine(to: CGPoint(x: garageX + garageW - 12, y: y))
        ctx.strokePath()
    }
    // Roof above garage.
    ctx.setFillColor(color(0.34, 0.30, 0.26))
    ctx.move(to: CGPoint(x: garageX - 8, y: garageY + garageH))
    ctx.addLine(to: CGPoint(x: garageX + garageW + 8, y: garageY + garageH))
    ctx.addLine(to: CGPoint(x: garageX + garageW * 0.5, y: garageY + garageH + H * 0.08))
    ctx.closePath()
    ctx.fillPath()
}

func drawBackyard(_ ctx: CGContext) {
    // Sky (top 58% of frame).
    fillGradient(ctx,
        colors: [color(0.50, 0.74, 0.88), color(0.78, 0.88, 0.92)],
        locations: [0, 1],
        from: CGPoint(x: 0, y: H), to: CGPoint(x: 0, y: H * 0.42),
        clipTo: CGRect(x: 0, y: H * 0.42, width: W, height: H * 0.58))
    // Distant trees along the horizon.
    for i in 0..<14 {
        let cx = CGFloat(i) * (W / 13)
        let cy = H * 0.42
        let rr = CGFloat.random(in: 30...62, using: &seed)
        ctx.setFillColor(color(0.18, 0.34, 0.22, 0.85))
        ctx.addArc(center: CGPoint(x: cx, y: cy), radius: rr, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.fillPath()
    }
    // Lawn (bottom 42% of frame).
    fillGradient(ctx,
        colors: [color(0.30, 0.52, 0.28), color(0.18, 0.36, 0.20)],
        locations: [0, 1],
        from: CGPoint(x: 0, y: H * 0.42), to: CGPoint(x: 0, y: 0),
        clipTo: CGRect(x: 0, y: 0, width: W, height: H * 0.42))
    // Wooden fence across the middle.
    let fenceY = H * 0.36
    ctx.setFillColor(color(0.45, 0.32, 0.20))
    ctx.fill(CGRect(x: 0, y: fenceY, width: W, height: 18))
    for i in 0..<20 {
        let x = CGFloat(i) * (W / 20)
        ctx.setFillColor(color(0.50, 0.36, 0.22))
        ctx.fill(CGRect(x: x, y: fenceY - 60, width: W / 20 - 6, height: 80))
        // Knot detail.
        ctx.setFillColor(color(0.30, 0.20, 0.10, 0.7))
        ctx.addArc(center: CGPoint(x: x + (W / 20) / 2 - 3, y: fenceY - 30), radius: 3, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.fillPath()
    }
    // Patio set in the foreground.
    let chairX = W * 0.18, chairY: CGFloat = 80
    roundedRect(ctx, CGRect(x: chairX, y: chairY, width: 120, height: 12), radius: 3, color(0.88, 0.88, 0.86))
    roundedRect(ctx, CGRect(x: chairX + 8, y: chairY - 60, width: 12, height: 60), radius: 3, color(0.88, 0.88, 0.86))
    roundedRect(ctx, CGRect(x: chairX + 100, y: chairY - 60, width: 12, height: 60), radius: 3, color(0.88, 0.88, 0.86))
    // BBQ silhouette.
    roundedRect(ctx, CGRect(x: W * 0.70, y: 60, width: 180, height: 100), radius: 10, color(0.16, 0.16, 0.18))
    rect(ctx, CGRect(x: W * 0.74, y: 30, width: 10, height: 30), color(0.16, 0.16, 0.18))
    rect(ctx, CGRect(x: W * 0.82, y: 30, width: 10, height: 30), color(0.16, 0.16, 0.18))
}

func drawGarageInterior(_ ctx: CGContext) {
    // Wall (full canvas backdrop).
    fillGradient(ctx,
        colors: [color(0.62, 0.58, 0.52), color(0.42, 0.38, 0.34)],
        locations: [0, 1],
        from: CGPoint(x: 0, y: H), to: CGPoint(x: 0, y: 0),
        extendEnds: true)
    // Concrete floor (bottom 38%).
    fillGradient(ctx,
        colors: [color(0.34, 0.34, 0.36), color(0.20, 0.20, 0.22)],
        locations: [0, 1],
        from: CGPoint(x: 0, y: H * 0.38), to: CGPoint(x: 0, y: 0),
        clipTo: CGRect(x: 0, y: 0, width: W, height: H * 0.38))
    // Garage door (closed) on the back wall.
    let doorX = W * 0.28, doorY = H * 0.38, doorW = W * 0.44, doorH = H * 0.45
    rect(ctx, CGRect(x: doorX, y: doorY, width: doorW, height: doorH), color(0.78, 0.78, 0.78))
    for i in 0..<6 {
        let y = doorY + CGFloat(i) * doorH / 6
        ctx.setStrokeColor(color(0, 0, 0, 0.18))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: doorX, y: y))
        ctx.addLine(to: CGPoint(x: doorX + doorW, y: y))
        ctx.strokePath()
    }
    // Shelves on the left wall.
    for i in 0..<4 {
        let y = H * 0.45 + CGFloat(i) * 70
        rect(ctx, CGRect(x: 30, y: y, width: 180, height: 6), color(0.40, 0.30, 0.20))
        // Boxes on shelves.
        if i % 2 == 0 {
            roundedRect(ctx, CGRect(x: 50, y: y + 6, width: 60, height: 44), radius: 4, color(0.78, 0.66, 0.46))
            roundedRect(ctx, CGRect(x: 120, y: y + 6, width: 70, height: 44), radius: 4, color(0.55, 0.55, 0.58))
        }
    }
    // Bicycle silhouette on the right.
    ctx.setStrokeColor(color(0, 0, 0, 0.7))
    ctx.setLineWidth(4)
    ctx.addArc(center: CGPoint(x: W * 0.82, y: 80), radius: 40, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()
    ctx.addArc(center: CGPoint(x: W * 0.94, y: 80), radius: 40, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()
    ctx.move(to: CGPoint(x: W * 0.82, y: 80))
    ctx.addLine(to: CGPoint(x: W * 0.88, y: 130))
    ctx.addLine(to: CGPoint(x: W * 0.94, y: 80))
    ctx.strokePath()
    ctx.move(to: CGPoint(x: W * 0.88, y: 130))
    ctx.addLine(to: CGPoint(x: W * 0.86, y: 160))
    ctx.strokePath()
}

func drawSideGate(_ ctx: CGContext) {
    // Late-afternoon ambient (top 45%).
    fillGradient(ctx,
        colors: [color(0.66, 0.78, 0.84), color(0.50, 0.62, 0.70)],
        locations: [0, 1],
        from: CGPoint(x: 0, y: H), to: CGPoint(x: 0, y: H * 0.55),
        clipTo: CGRect(x: 0, y: H * 0.55, width: W, height: H * 0.45))
    // Cobblestone path (bottom 55%).
    fillGradient(ctx,
        colors: [color(0.55, 0.50, 0.46), color(0.32, 0.30, 0.28)],
        locations: [0, 1],
        from: CGPoint(x: 0, y: H * 0.55), to: CGPoint(x: 0, y: 0),
        clipTo: CGRect(x: 0, y: 0, width: W, height: H * 0.55))
    // Cobble pattern.
    for r in 0..<10 {
        for c in 0..<14 {
            let x = CGFloat(c) * (W / 13) + (r % 2 == 0 ? 0 : W / 26)
            let y = CGFloat(r) * (H * 0.55 / 9)
            ctx.setFillColor(color(0.40, 0.36, 0.34, 0.6))
            ctx.addArc(center: CGPoint(x: x, y: y), radius: 18, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.fillPath()
        }
    }
    // Wooden side fence rising on each side, gate in the middle.
    let fenceTop = H * 0.78
    for side in [CGFloat(0), W * 0.62] {
        let x = side
        rect(ctx, CGRect(x: x, y: H * 0.20, width: W * 0.38, height: fenceTop - H * 0.20), color(0.45, 0.32, 0.22))
        for i in 0..<6 {
            let px = x + 8 + CGFloat(i) * (W * 0.38 / 6)
            rect(ctx, CGRect(x: px, y: H * 0.20, width: 38, height: fenceTop - H * 0.20), color(0.55, 0.40, 0.26))
        }
    }
    // Gate.
    let gateX = W * 0.38, gateW = W * 0.24, gateY = H * 0.26, gateH = H * 0.50
    rect(ctx, CGRect(x: gateX, y: gateY, width: gateW, height: gateH), color(0.38, 0.28, 0.20))
    for i in 0..<5 {
        let px = gateX + 10 + CGFloat(i) * (gateW / 5)
        rect(ctx, CGRect(x: px, y: gateY + 10, width: 28, height: gateH - 20), color(0.50, 0.36, 0.24))
    }
    // Iron hinges.
    ctx.setFillColor(color(0.08, 0.08, 0.08))
    ctx.fill(CGRect(x: gateX + 4, y: gateY + 30, width: 30, height: 12))
    ctx.fill(CGRect(x: gateX + 4, y: gateY + gateH - 42, width: 30, height: 12))
}

func drawHallway(_ ctx: CGContext) {
    // Interior wall warm wash (full canvas backdrop).
    fillGradient(ctx,
        colors: [color(0.92, 0.86, 0.74), color(0.62, 0.54, 0.42)],
        locations: [0, 1],
        from: CGPoint(x: 0, y: H), to: CGPoint(x: 0, y: 0),
        extendEnds: true)
    // Wooden floor receding to a vanishing point.
    ctx.setFillColor(color(0.42, 0.28, 0.18))
    ctx.move(to: CGPoint(x: 0, y: 0))
    ctx.addLine(to: CGPoint(x: W, y: 0))
    ctx.addLine(to: CGPoint(x: W * 0.62, y: H * 0.42))
    ctx.addLine(to: CGPoint(x: W * 0.38, y: H * 0.42))
    ctx.closePath()
    ctx.fillPath()
    // Floor plank lines.
    for i in 1..<10 {
        let t = CGFloat(i) / 10
        let yStart = H * 0.42 * (1 - t * 0.8)
        let xLeft = W * 0.38 + (W * -0.38) * t * 0.6
        let xRight = W * 0.62 + (W * 0.38) * t * 0.6
        ctx.setStrokeColor(color(0, 0, 0, 0.2))
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: xLeft, y: yStart))
        ctx.addLine(to: CGPoint(x: xRight, y: yStart))
        ctx.strokePath()
    }
    // Side walls.
    ctx.setFillColor(color(0.70, 0.62, 0.50))
    ctx.move(to: CGPoint(x: 0, y: 0))
    ctx.addLine(to: CGPoint(x: 0, y: H))
    ctx.addLine(to: CGPoint(x: W * 0.38, y: H * 0.42))
    ctx.closePath()
    ctx.fillPath()
    ctx.setFillColor(color(0.78, 0.70, 0.58))
    ctx.move(to: CGPoint(x: W, y: 0))
    ctx.addLine(to: CGPoint(x: W, y: H))
    ctx.addLine(to: CGPoint(x: W * 0.62, y: H * 0.42))
    ctx.closePath()
    ctx.fillPath()
    // Doorway at the end.
    let doorW = W * 0.10, doorH = H * 0.36
    let doorX = W * 0.5 - doorW / 2
    let doorY = H * 0.18
    rect(ctx, CGRect(x: doorX, y: doorY, width: doorW, height: doorH), color(0.20, 0.16, 0.12))
    // Picture frames on left wall.
    for i in 0..<3 {
        let cx = W * 0.10 + CGFloat(i) * W * 0.10
        let cy = H * 0.62 - CGFloat(i) * H * 0.06
        let fw: CGFloat = 70, fh: CGFloat = 90
        roundedRect(ctx, CGRect(x: cx - fw / 2, y: cy - fh / 2, width: fw, height: fh), radius: 2, color(0.95, 0.94, 0.90))
        rect(ctx, CGRect(x: cx - fw / 2 + 8, y: cy - fh / 2 + 8, width: fw - 16, height: fh - 16), color(0.50, 0.66, 0.72))
    }
}

// Deterministic PRNG so re-running the script produces identical PNGs —
// useful for committing the output to the repo without spurious diffs.
struct DeterministicGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}
var seed = DeterministicGenerator(state: 0xC0DEFACE)

// MARK: - What moves in the demo videos
//
// Each function draws one moving thing at `t` seconds. It is out of the
// picture at both ends of the video, or back where it started, so the last
// frame leads into the first.

/// 0 until `start` and 1 from `end` on, with a soft change in between.
func ease(_ t: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGFloat {
    let x = min(max((t - start) / (end - start), 0), 1)
    return x * x * (3 - 2 * x)
}

/// Where a foot is, seen from the hip, over one stride. For the first half it
/// stands on the ground and goes back as fast as the body goes forward, so it
/// doesn't slide. Then it swings forward through the air.
func foot(_ stride: CGFloat, step: CGFloat, lift: CGFloat) -> CGPoint {
    let part = 2 * (stride - stride.rounded(.down))
    if part < 1 { return CGPoint(x: step * (0.5 - part), y: 0) }
    return CGPoint(x: step * (ease(part, 1, 2) - 0.5), y: lift * sin(.pi * (part - 1)))
}

/// The knee or elbow between two points, `length` away from both. It bends
/// forward for 1 and back for -1.
func joint(_ a: CGPoint, _ b: CGPoint, length: CGFloat, bend: CGFloat) -> CGPoint {
    let across = CGVector(dx: b.x - a.x, dy: b.y - a.y)
    let distance = hypot(across.dx, across.dy)
    let out = bend * max(length * length - distance * distance / 4, 0).squareRoot() / distance
    return CGPoint(x: (a.x + b.x) / 2 - across.dy * out, y: (a.y + b.y) / 2 + across.dx * out)
}

func limb(_ ctx: CGContext, _ points: [CGPoint], width: CGFloat, _ c: CGColor) {
    ctx.setStrokeColor(c)
    ctx.setLineWidth(width)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.addLines(between: points)
    ctx.strokePath()
}

func ellipse(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ c: CGColor) {
    ctx.setFillColor(c)
    ctx.fillEllipse(in: CGRect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry))
}

/// Somebody with a package walks up from the left, waits at the door, and
/// leaves the way they came.
func drawVisitor(_ ctx: CGContext, _ t: CGFloat) {
    let arrives: CGFloat = 4, leaves: CGFloat = 7.6, slowing: CGFloat = 0.6
    // Seconds of walking between here and the door, the same both ways.
    let walk = max(arrives - t, t - leaves, 0)
    let pace = min(walk / slowing, 1)
    let distance = 230 * (walk < slowing ? walk * walk / (2 * slowing) : walk - slowing / 2)
    // 0° faces right along the wall, 90° the door, 180° left. The body is
    // symmetrical, so past 90° it is the mirror image.
    let turn = 60 * ease(t, arrives - 0.5, arrives + 0.4) + 120 * ease(t, leaves - 0.6, leaves + 0.3)
    let along = abs(cos(turn * .pi / 180)), toward = sin(turn * .pi / 180)
    let size = 1 + distance / 7000

    ctx.translateBy(x: 600 - distance, y: 135 - distance / 20)
    ctx.scaleBy(x: turn > 90 ? -size : size, y: size)
    ellipse(ctx, 0, 2, 84, 15, color(0, 0, 0, 0.3))

    let step: CGFloat = 110
    // The logarithm makes up for `size`, or the feet would slide. At the door
    // one foot has just come up beside the other.
    let steps = 0.5 + (turn > 90 ? 1 : -1) * 7000 * log(size) / step
    // The hips swing over the foot on the ground, so that leg stays nearly
    // straight.
    let ahead = step * (0.5 - (steps - steps.rounded(.down)))
    let hipY = 16 + (176.5 * 176.5 - ahead * ahead).squareRoot()
    // Breathing moves the upper body only.
    let waist = hipY + 1.5 * sin(2 * .pi * t / 3)
    // Where a point goes in the picture: `p` is the side view, `right` is how
    // far it is to the person's right.
    func place(_ p: CGPoint, _ right: CGFloat) -> CGPoint {
        CGPoint(x: p.x * along + right * toward, y: p.y)
    }
    let jacket = color(0.62, 0.22, 0.30), skin = color(0.72, 0.52, 0.38)

    // Whatever is farther away is drawn first.
    var parts: [(away: CGFloat, draw: () -> Void)] = []
    for side: CGFloat in [-1, 1] {
        // How much closer to the camera this side is, from -1 to 1. The closer
        // leg and arm are lighter.
        let near = side * min(2 * along, 1)
        parts.append((10 - side * along, {
            let sole = foot((side > 0 ? steps : steps + 1) / 2, step: step, lift: 22 * pace)
            let hip = CGPoint(x: 0, y: hipY), ankle = CGPoint(x: sole.x, y: sole.y + 16)
            let leg = [hip, joint(hip, ankle, length: 89, bend: 1), ankle].map { place($0, 20 * side) }
            limb(ctx, leg, width: 36, color(0.145 + 0.025 * near, 0.165 + 0.025 * near, 0.235 + 0.035 * near))
            limb(ctx, [place(CGPoint(x: ankle.x - 4, y: ankle.y - 6), 20 * side),
                       place(CGPoint(x: ankle.x + 22, y: ankle.y - 6), 20 * side)],
                 width: 20, color(0.08, 0.08, 0.10))
        }))
        parts.append((side * -46 * along, {
            let shoulder = CGPoint(x: 0, y: waist + 124), hand = CGPoint(x: 66, y: waist + 52)
            let arm = [shoulder, joint(shoulder, hand, length: 53, bend: -1), hand].map { place($0, 46 * side) }
            limb(ctx, arm, width: 30, color(0.48 + 0.06 * near, 0.155 + 0.025 * near, 0.22 + 0.03 * near))
            ellipse(ctx, arm[2].x, arm[2].y, 14, 14, skin)
        }))
    }
    parts.append((1 + 90 * toward, {
        // The package shows two faces: the one by the body, and its side.
        let back = 130 * toward, front = 88 * along
        let left = 92 * along - (back + front) / 2, bottom = waist + 14
        for (x, width, c) in [(left, back, color(0.66, 0.54, 0.38)), (left + back, front, color(0.80, 0.67, 0.48))] {
            rect(ctx, CGRect(x: x, y: bottom, width: width, height: 92), c)
            rect(ctx, CGRect(x: x + width * 0.42, y: bottom + 52, width: width * 0.16, height: 40), color(0.92, 0.84, 0.68))
        }
    }))
    parts.append((0, {
        let head = CGPoint(x: 5 * along, y: waist + 178)
        limb(ctx, [CGPoint(x: 0, y: waist + 130), head], width: 26, skin)
        let hips = 27 * toward + 14 * along, shoulders = 34 * toward + 15 * along
        let torso = [CGPoint(x: -hips, y: waist + 2), CGPoint(x: -shoulders, y: waist + 122),
                     CGPoint(x: shoulders, y: waist + 122), CGPoint(x: hips, y: waist + 2)]
        limb(ctx, torso + [torso[0]], width: 42, jacket)
        ctx.addLines(between: torso)
        ctx.setFillColor(jacket)
        ctx.fillPath()
        ctx.saveGState()
        ctx.addEllipse(in: CGRect(x: head.x - 31, y: head.y - 35, width: 62, height: 70))
        ctx.clip()
        rect(ctx, CGRect(x: head.x - 31, y: head.y - 35, width: 62, height: 70), skin)
        ellipse(ctx, head.x - 30 * along, head.y, 32, 28, color(0.20, 0.13, 0.10))
        ctx.restoreGState()
        // A plain cap.
        limb(ctx, [CGPoint(x: head.x, y: head.y + 8), CGPoint(x: head.x + 50 * along, y: head.y + 8)], width: 9, color(0.42, 0.13, 0.19))
        ctx.setFillColor(jacket)
        ctx.addArc(center: CGPoint(x: head.x, y: head.y + 4), radius: 35, startAngle: 0, endAngle: .pi, clockwise: false)
        ctx.fillPath()
    }))
    for part in parts.sorted(by: { $0.away > $1.away }) { part.draw() }
}

/// A red car drives through from left to right, with its lights on.
func drawCar(_ ctx: CGContext, _ t: CGFloat) {
    let x = W / 2 + 300 * (t - 5)
    ctx.translateBy(x: x, y: 50)

    // Light on the ground ahead.
    ctx.saveGState()
    ctx.addLines(between: [CGPoint(x: 252, y: 80), CGPoint(x: 600, y: 74), CGPoint(x: 600, y: -40), CGPoint(x: 252, y: 68)])
    ctx.clip()
    fillGradient(ctx, colors: [color(1, 0.94, 0.74, 0.45), color(1, 0.94, 0.74, 0)], locations: [0, 1],
                 from: CGPoint(x: 256, y: 0), to: CGPoint(x: 600, y: 0))
    ctx.restoreGState()
    ellipse(ctx, 0, 0, 285, 16, color(0, 0, 0, 0.45))

    let body = CGMutablePath()
    body.move(to: CGPoint(x: -258, y: 28))
    body.addQuadCurve(to: CGPoint(x: -262, y: 92), control: CGPoint(x: -276, y: 60))
    body.addQuadCurve(to: CGPoint(x: -206, y: 110), control: CGPoint(x: -250, y: 108))
    body.addCurve(to: CGPoint(x: -50, y: 170), control1: CGPoint(x: -160, y: 152), control2: CGPoint(x: -120, y: 170))
    body.addCurve(to: CGPoint(x: 112, y: 108), control1: CGPoint(x: 20, y: 170), control2: CGPoint(x: 60, y: 140))
    body.addQuadCurve(to: CGPoint(x: 258, y: 78), control: CGPoint(x: 226, y: 104))
    body.addQuadCurve(to: CGPoint(x: 264, y: 28), control: CGPoint(x: 276, y: 50))
    body.closeSubpath()
    ctx.saveGState()
    ctx.addPath(body)
    ctx.clip()
    fillGradient(ctx, colors: [color(0.88, 0.24, 0.20), color(0.70, 0.12, 0.12), color(0.38, 0.06, 0.08)], locations: [0, 0.5, 1],
                 from: CGPoint(x: 0, y: 170), to: CGPoint(x: 0, y: 28))
    for wheel: CGFloat in [-160, 164] { ellipse(ctx, wheel, 38, 50, 50, color(0.05, 0.05, 0.06)) }
    ctx.restoreGState()

    // Windows, dark because it's evening.
    ctx.setFillColor(color(0.10, 0.12, 0.20))
    ctx.move(to: CGPoint(x: -176, y: 112))
    ctx.addCurve(to: CGPoint(x: -62, y: 158), control1: CGPoint(x: -140, y: 146), control2: CGPoint(x: -112, y: 158))
    ctx.addLine(to: CGPoint(x: -54, y: 112))
    ctx.closePath()
    ctx.move(to: CGPoint(x: -42, y: 112))
    ctx.addLine(to: CGPoint(x: -50, y: 158))
    ctx.addCurve(to: CGPoint(x: 84, y: 112), control1: CGPoint(x: 10, y: 158), control2: CGPoint(x: 46, y: 136))
    ctx.closePath()
    ctx.fillPath()
    // Doors and handles.
    limb(ctx, [CGPoint(x: -50, y: 106), CGPoint(x: -56, y: 40)], width: 2, color(0.30, 0.04, 0.06))
    limb(ctx, [CGPoint(x: 84, y: 106), CGPoint(x: 76, y: 40)], width: 2, color(0.30, 0.04, 0.06))
    limb(ctx, [CGPoint(x: -84, y: 92), CGPoint(x: -66, y: 92)], width: 5, color(0.45, 0.08, 0.09))
    limb(ctx, [CGPoint(x: 46, y: 92), CGPoint(x: 64, y: 92)], width: 5, color(0.45, 0.08, 0.09))
    ellipse(ctx, 250, 74, 13, 9, color(1, 0.97, 0.84))
    ellipse(ctx, -262, 84, 7, 11, color(1, 0.30, 0.22))

    for wheel: CGFloat in [-160, 164] {
        ellipse(ctx, wheel, 38, 38, 38, color(0.09, 0.09, 0.10))
        ellipse(ctx, wheel, 38, 25, 25, color(0.62, 0.63, 0.67))
        for spoke in 0..<5 {
            let angle = CGFloat(spoke) * 2 * .pi / 5 - x / 38
            limb(ctx, [CGPoint(x: wheel + 8 * cos(angle), y: 38 + 8 * sin(angle)),
                       CGPoint(x: wheel + 19 * cos(angle), y: 38 + 19 * sin(angle))], width: 6, color(0.24, 0.24, 0.27))
        }
    }
}

/// A dog runs through from left to right.
func drawDog(_ ctx: CGContext, _ t: CGFloat) {
    let x = W / 2 + 400 * (t - 5)
    let step: CGFloat = 96
    let stride = x / (2 * step)
    // The back and the front go up and down in turns.
    let rock = 7 * sin(2 * .pi * stride)
    let coat = color(0.86, 0.64, 0.36), shade = color(0.66, 0.46, 0.24), dark = color(0.50, 0.32, 0.18)
    ctx.translateBy(x: x, y: 16)
    ellipse(ctx, 5, 0, 120, 11, color(0, 0, 0, 0.28))

    func leg(_ x: CGFloat, _ y: CGFloat, _ part: CGFloat, bend: CGFloat, _ c: CGColor) {
        let hip = CGPoint(x: x, y: y)
        let paw = foot(stride + part, step: step, lift: 30)
        let end = CGPoint(x: x + paw.x, y: paw.y + 8)
        limb(ctx, [hip, joint(hip, end, length: 48, bend: bend), end], width: 17, c)
        limb(ctx, [end, CGPoint(x: end.x + 9, y: end.y)], width: 14, c)
    }
    leg(-60, 82 + rock, 0.12, bend: -1, shade)
    leg(56, 82 - rock, 0.62, bend: 1, shade)
    limb(ctx, [CGPoint(x: -78, y: 104 + rock), CGPoint(x: -112, y: 122 + rock), CGPoint(x: -138, y: 126 + 2 * rock)], width: 13, coat)
    limb(ctx, [CGPoint(x: -60, y: 96 + rock), CGPoint(x: 52, y: 98 - rock)], width: 50, coat)
    ellipse(ctx, 24, 95 - rock / 2, 64, 33, coat)
    leg(-60, 82 + rock, 0, bend: -1, coat)
    leg(56, 82 - rock, 0.5, bend: 1, coat)

    ctx.translateBy(x: 0, y: -rock / 2)
    limb(ctx, [CGPoint(x: 62, y: 106), CGPoint(x: 98, y: 142)], width: 36, coat)
    limb(ctx, [CGPoint(x: 70, y: 134), CGPoint(x: 94, y: 112)], width: 8, color(0.16, 0.36, 0.62))
    limb(ctx, [CGPoint(x: 116, y: 146), CGPoint(x: 146, y: 141)], width: 20, coat)
    ellipse(ctx, 108, 150, 27, 24, coat)
    ellipse(ctx, 155, 145, 7, 6, color(0.10, 0.08, 0.08))
    ellipse(ctx, 121, 156, 4, 4, color(0.10, 0.08, 0.08))
    limb(ctx, [CGPoint(x: 98, y: 164), CGPoint(x: 80, y: 150 + rock)], width: 17, dark)
}

/// Nobody is in the garage. The sun shines through a window behind the
/// camera, and clouds dim it slowly, in one full wave.
func drawSunlight(_ ctx: CGContext, _ t: CGFloat) {
    let sun = (1 + sin(2 * .pi * t / 12)) / 2
    rect(ctx, CGRect(x: 0, y: 0, width: W, height: H), color(0, 0, 0, 0.42 * (1 - sun)))
    // Only the shadow of the two panes falls into the picture. That gives the
    // light soft edges.
    ctx.setBlendMode(.plusLighter)
    ctx.setShadow(offset: CGSize(width: W, height: 0), blur: 45, color: color(1, 0.80, 0.50, 0.3 * sun))
    for side: CGFloat in [-1, 1] {
        ctx.addLines(between: [CGPoint(x: -W / 2 + 18 * side, y: 220), CGPoint(x: -W / 2 + 140 * side, y: 220),
                               CGPoint(x: -W / 2 + 200 * side, y: 65), CGPoint(x: -W / 2 + 26 * side, y: 65)])
    }
    ctx.setFillColor(color(1, 1, 1))
    ctx.fillPath()
}

// MARK: - Render all scenes

struct Scene {
    var slug: String
    var label: String
    var timestamp: String
    var draw: (CGContext) -> Void
    /// What moves in the demo video. Without it, the demo has no such camera.
    var drawMoving: ((CGContext, CGFloat) -> Void)?
}

let scenes = [
    Scene(slug: "front-door", label: "Front Door", timestamp: "2026-05-12  08:32:14", draw: drawFrontPorch, drawMoving: drawVisitor),
    Scene(slug: "driveway", label: "Driveway", timestamp: "2026-05-12  20:14:07", draw: drawDriveway, drawMoving: drawCar),
    Scene(slug: "backyard", label: "Backyard", timestamp: "2026-05-12  14:08:51", draw: drawBackyard, drawMoving: drawDog),
    Scene(slug: "garage", label: "Garage", timestamp: "2026-05-12  17:42:33", draw: drawGarageInterior, drawMoving: drawSunlight),
    Scene(slug: "side-gate", label: "Side Gate", timestamp: "2026-05-12  16:21:09", draw: drawSideGate),
    Scene(slug: "hallway", label: "Hallway", timestamp: "2026-05-12  09:55:02", draw: drawHallway),
]

/// Writes demo-{slug}.mp4, and the frame at second 5 as demo-{slug}.jpg.
func writeDemo(_ scene: Scene, still: CGImage, drawMoving: (CGContext, CGFloat) -> Void) async throws {
    let fps: Int32 = 15, frames = 180
    let url = outDir.appendingPathComponent("demo-\(scene.slug).mp4")
    try? FileManager.default.removeItem(at: url)
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: Int(W),
        AVVideoHeightKey: Int(H),
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
        AVVideoCompressionPropertiesKey: [
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            AVVideoAverageBitRateKey: 800_000,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalKey: 30,
            AVVideoAllowFrameReorderingKey: false,
            // Without it the first frame is much coarser than the last, and
            // the picture jumps when the video starts over.
            kVTCompressionPropertyKey_MaxAllowedFrameQP as String: 20,
        ],
    ])
    let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
    try writer.start()
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<frames {
        var pixels: CVPixelBuffer!
        CVPixelBufferCreate(nil, Int(W), Int(H), kCVPixelFormatType_32BGRA, nil, &pixels)
        CVPixelBufferLockBaseAddress(pixels, [])
        let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(pixels), width: Int(W), height: Int(H), bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        ctx.draw(still, in: CGRect(x: 0, y: 0, width: W, height: H))
        ctx.saveGState()
        drawMoving(ctx, CGFloat(frame) / CGFloat(fps))
        ctx.restoreGState()
        applyCameraChrome(ctx, timestamp: scene.timestamp, label: scene.label)
        if frame == 5 * Int(fps) {
            writeImage(ctx, to: outDir.appendingPathComponent("demo-\(scene.slug).jpg"), as: .jpeg)
        }
        CVPixelBufferUnlockBaseAddress(pixels, [])
        try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: pixels), with: CMTime(value: CMTimeValue(frame), timescale: fps))
    }
    receiver.finish()
    writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: fps))
    await writer.finishWriting()
    if let error = writer.error { throw error }
    FileHandle.standardOutput.write(Data("Wrote \(url.path)\n".utf8))
}

for scene in scenes {
    let ctx = newContext()
    scene.draw(ctx)
    if isDemo {
        guard let drawMoving = scene.drawMoving else { continue }
        try await writeDemo(scene, still: ctx.makeImage()!, drawMoving: drawMoving)
    } else {
        applyCameraChrome(ctx, timestamp: scene.timestamp, label: scene.label)
        let url = outDir.appendingPathComponent("\(scene.slug).png")
        writeImage(ctx, to: url, as: .png)
        FileHandle.standardOutput.write(Data("Wrote \(url.path)\n".utf8))
    }
}
