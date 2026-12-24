#!/usr/bin/env swift
// Generate the Reolens app icon master (1024×1024 PNG) using CoreGraphics.
//
// Reproducible, no external dependencies — only the macOS SDK. Run from the
// repo root:
//
//     swift Scripts/make-icon.swift
//
// Output: Resources/icon-master.png
//
// Design: dark teal-to-indigo squircle backdrop with a centered "lens / eye"
// glyph (camera-aperture ring + cyan iris + dark pupil + specular highlight).
// Flat, modern, scales cleanly to 16 px.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// With four arguments it draws one piece at any size, for the Apple TV and
// Watch icons (see build-tv-watch-icons.sh):
//
//     swift Scripts/make-icon.swift <width> <height> <back|lens|flat> <output.png>

let args = CommandLine.arguments
guard args.count == 1 || (args.count == 5 && ["back", "lens", "flat"].contains(args[3])
    && (Int(args[1]) ?? 0) > 0 && (Int(args[2]) ?? 0) > 0)
else {
    FileHandle.standardError.write(Data("usage: make-icon.swift [<width> <height> <back|lens|flat> <output.png>]\n".utf8))
    exit(1)
}
let piece = args.count == 5 ? args[3] : "master"
let WIDTH = args.count == 5 ? CGFloat(Double(args[1])!) : 1024
let HEIGHT = args.count == 5 ? CGFloat(Double(args[2])!) : 1024
let SIZE = min(WIDTH, HEIGHT)

// MARK: - Output path (Resources/icon-master.png at repo root)

let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0])
let scriptDir = scriptURL.deletingLastPathComponent()
let repoRoot = scriptDir.deletingLastPathComponent()
let outputDir = repoRoot.appendingPathComponent("Resources", isDirectory: true)
try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
let outputURL = args.count == 5
    ? URL(fileURLWithPath: args[4])
    : outputDir.appendingPathComponent("icon-master.png")

// MARK: - Drawing helpers

let space = CGColorSpaceCreateDeviceRGB()

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a])!
}

func makeContext() -> CGContext {
    guard let ctx = CGContext(
        data: nil,
        width: Int(WIDTH),
        height: Int(HEIGHT),
        bitsPerComponent: 8,
        bytesPerRow: Int(WIDTH) * 4,
        space: space,
        // The opaque pieces carry no alpha channel.
        bitmapInfo: (piece == "back" || piece == "flat"
            ? CGImageAlphaInfo.noneSkipLast
            : CGImageAlphaInfo.premultipliedLast).rawValue
    ) else {
        FileHandle.standardError.write(Data("failed to allocate bitmap context\n".utf8))
        exit(1)
    }
    return ctx
}

let ctx = makeContext()

// Transparent, or black under the opaque pieces, which the gradient covers.
ctx.setFillColor(color(0, 0, 0, 0))
ctx.fill(CGRect(x: 0, y: 0, width: WIDTH, height: HEIGHT))

// MARK: - Background squircle (gradient-filled)

if piece != "lens" {
    // Apple TV and Watch cut the corners themselves.
    let inset = piece == "master" ? SIZE * 0.045 : 0
    let bgRect = CGRect(x: inset, y: inset, width: WIDTH - 2 * inset, height: HEIGHT - 2 * inset)
    let bgRadius = piece == "master" ? SIZE * 0.225 : 0  // matches macOS Big Sur+ squircle curvature

    ctx.saveGState()
    let bgPath = CGPath(roundedRect: bgRect, cornerWidth: bgRadius, cornerHeight: bgRadius, transform: nil)
    ctx.addPath(bgPath)
    ctx.clip()

    let topColor = color(0.16, 0.34, 0.55)   // slate blue
    let bottomColor = color(0.07, 0.13, 0.24) // deep indigo
    let gradient = CGGradient(
        colorsSpace: space,
        colors: [topColor, bottomColor] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: WIDTH / 2, y: HEIGHT - inset),
        end:   CGPoint(x: WIDTH / 2, y: inset),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    ctx.restoreGState()
}

// MARK: - Lens body

if piece != "back" {
    let cx = WIDTH / 2
    let cy = HEIGHT / 2
    let outerR = SIZE * 0.30
    let ringW = SIZE * 0.045

    ctx.saveGState()
    ctx.setStrokeColor(color(0.95, 0.97, 1.0, 0.95))
    ctx.setLineWidth(ringW)
    ctx.beginPath()
    ctx.addArc(center: CGPoint(x: cx, y: cy), radius: outerR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()
    ctx.restoreGState()

    // Iris (cyan disc)
    let irisR = outerR * 0.62
    ctx.saveGState()
    ctx.setFillColor(color(0.10, 0.65, 0.85))
    ctx.beginPath()
    ctx.addArc(center: CGPoint(x: cx, y: cy), radius: irisR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.fillPath()
    ctx.restoreGState()

    // Pupil
    let pupilR = irisR * 0.45
    ctx.saveGState()
    ctx.setFillColor(color(0.05, 0.08, 0.16))
    ctx.beginPath()
    ctx.addArc(center: CGPoint(x: cx, y: cy), radius: pupilR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.fillPath()
    ctx.restoreGState()

    // Specular highlight
    let hiR = pupilR * 0.42
    let hx = cx - pupilR * 0.35
    let hy = cy + pupilR * 0.35
    ctx.saveGState()
    ctx.setFillColor(color(1.0, 1.0, 1.0, 0.92))
    ctx.beginPath()
    ctx.addArc(center: CGPoint(x: hx, y: hy), radius: hiR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.fillPath()
    ctx.restoreGState()
}

// MARK: - Write PNG

guard let image = ctx.makeImage() else {
    FileHandle.standardError.write(Data("failed to render CGImage\n".utf8))
    exit(1)
}

let pngType = UTType.png.identifier as CFString
guard let dest = CGImageDestinationCreateWithURL(outputURL as CFURL, pngType, 1, nil) else {
    FileHandle.standardError.write(Data("failed to create image destination\n".utf8))
    exit(1)
}
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else {
    FileHandle.standardError.write(Data("failed to finalize PNG\n".utf8))
    exit(1)
}

print("wrote \(outputURL.path)")
