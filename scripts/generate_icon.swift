#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

// Renders a crisp 1024x1024 macOS icon for RAW CONTEXT / WeChat for Agent.
let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "assets/AppIcon-1024.png"
let size: CGFloat = 1024

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(size),
    pixelsHigh: Int(size),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = ctx
let cg = ctx.cgContext

// Outer macOS icon inset
let inset: CGFloat = 86
let cardRect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 192, yRadius: 192)

// Subtle drop shadow
cg.saveGState()
cg.setShadow(offset: CGSize(width: 0, height: -18), blur: 36, color: NSColor.black.withAlphaComponent(0.32).cgColor)
NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.11, alpha: 1.0).setFill()
cardPath.fill()
cg.restoreGState()

// Background gradient (deep graphite to forest obsidian)
cg.saveGState()
cardPath.addClip()
let bgColors = [
    NSColor(calibratedRed: 0.09, green: 0.13, blue: 0.13, alpha: 1.0).cgColor,
    NSColor(calibratedRed: 0.05, green: 0.07, blue: 0.08, alpha: 1.0).cgColor,
] as CFArray
if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: bgColors, locations: [0.0, 1.0]) {
    cg.drawLinearGradient(grad, start: CGPoint(x: 0, y: size), end: CGPoint(x: size, y: 0), options: [])
}

// Soft emerald radial glow
let glowColors = [
    NSColor(calibratedRed: 0.09, green: 0.78, blue: 0.48, alpha: 0.28).cgColor,
    NSColor(calibratedRed: 0.09, green: 0.78, blue: 0.48, alpha: 0.0).cgColor,
] as CFArray
if let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors, locations: [0.0, 1.0]) {
    cg.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: size * 0.36, y: size * 0.68),
        startRadius: 0,
        endCenter: CGPoint(x: size * 0.36, y: size * 0.68),
        endRadius: 430,
        options: [.drawsBeforeStartLocation]
    )
}
cg.restoreGState()

// Inner hairline border
NSColor.white.withAlphaComponent(0.12).setStroke()
cardPath.lineWidth = 4
cardPath.stroke()

// Primary emerald chat bubble + unified tail
let bubbleRect = CGRect(x: 230, y: 390, width: 410, height: 300)
let bubblePath = NSBezierPath(roundedRect: bubbleRect, xRadius: 96, yRadius: 96)
let tail = NSBezierPath()
tail.move(to: CGPoint(x: 295, y: 410))
tail.line(to: CGPoint(x: 252, y: 332))
tail.line(to: CGPoint(x: 375, y: 396))
tail.close()
bubblePath.append(tail)

let emeraldColors = [
    NSColor(calibratedRed: 0.13, green: 0.80, blue: 0.51, alpha: 1.0).cgColor,
    NSColor(calibratedRed: 0.05, green: 0.58, blue: 0.38, alpha: 1.0).cgColor,
] as CFArray
cg.saveGState()
bubblePath.addClip()
if let bGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: emeraldColors, locations: [0.0, 1.0]) {
    cg.drawLinearGradient(
        bGrad,
        start: CGPoint(x: bubbleRect.minX, y: bubbleRect.maxY),
        end: CGPoint(x: bubbleRect.maxX, y: bubbleRect.minY - 60),
        options: []
    )
}
cg.restoreGState()

// Clean horizontal chat lines inside bubble
NSColor.white.withAlphaComponent(0.92).setFill()
NSBezierPath(roundedRect: CGRect(x: 298, y: 570, width: 220, height: 28), xRadius: 14, yRadius: 14).fill()
NSColor.white.withAlphaComponent(0.75).setFill()
NSBezierPath(roundedRect: CGRect(x: 298, y: 510, width: 270, height: 28), xRadius: 14, yRadius: 14).fill()
NSColor.white.withAlphaComponent(0.55).setFill()
NSBezierPath(roundedRect: CGRect(x: 298, y: 450, width: 170, height: 28), xRadius: 14, yRadius: 14).fill()

// Secondary crisp Markdown / Agent card overlapping bottom-right
let docRect = CGRect(x: 470, y: 230, width: 324, height: 286)
let docPath = NSBezierPath(roundedRect: docRect, xRadius: 68, yRadius: 68)
cg.saveGState()
cg.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.35).cgColor)
NSColor(calibratedRed: 0.96, green: 0.97, blue: 0.98, alpha: 0.98).setFill()
docPath.fill()
cg.restoreGState()

// ">" and "_" Codex/Agent terminal prompt symbol inside card
let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.monospacedSystemFont(ofSize: 132, weight: .bold),
    .foregroundColor: NSColor(calibratedRed: 0.06, green: 0.14, blue: 0.12, alpha: 1.0),
]
let promptStr = NSAttributedString(string: ">_", attributes: attrs)
let textSize = promptStr.size()
promptStr.draw(at: CGPoint(
    x: docRect.midX - textSize.width / 2,
    y: docRect.midY - textSize.height / 2 + 4
))

NSGraphicsContext.restoreGraphicsState()

let outURL = URL(fileURLWithPath: outPath)
try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("Failed to encode PNG\n", stderr)
    exit(1)
}
try pngData.write(to: outURL)
print("Generated icon: \(outURL.path)")
