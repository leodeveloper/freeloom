#!/usr/bin/env swift
import AppKit
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate_icon.swift <output.iconset>\n", stderr)
    exit(1)
}

let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

func renderIcon(size: Int) -> Data? {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )
    guard let rep, let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ctx

    let cg = ctx.cgContext
    let rect = CGRect(x: 0, y: 0, width: size, height: size)
    let inset = CGFloat(size) * 0.08
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let radius = CGFloat(size) * 0.22

    let path = CGPath(roundedRect: cardRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    cg.saveGState()
    cg.addPath(path)
    cg.clip()

    let colors = [
        NSColor(calibratedRed: 0.34, green: 0.30, blue: 0.96, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.94, green: 0.26, blue: 0.44, alpha: 1.0).cgColor
    ] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0])!
    cg.drawLinearGradient(
        gradient,
        start: CGPoint(x: cardRect.minX, y: cardRect.maxY),
        end: CGPoint(x: cardRect.maxX, y: cardRect.minY),
        options: []
    )
    cg.restoreGState()

    // Inner screen frame
    let screenRect = CGRect(
        x: CGFloat(size) * 0.22,
        y: CGFloat(size) * 0.30,
        width: CGFloat(size) * 0.56,
        height: CGFloat(size) * 0.40
    )
    let screenPath = CGPath(roundedRect: screenRect, cornerWidth: CGFloat(size) * 0.05, cornerHeight: CGFloat(size) * 0.05, transform: nil)
    cg.setFillColor(NSColor.white.withAlphaComponent(0.22).cgColor)
    cg.addPath(screenPath)
    cg.fillPath()
    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.88).cgColor)
    cg.setLineWidth(max(1.5, CGFloat(size) * 0.032))
    cg.addPath(screenPath)
    cg.strokePath()

    // Corner face circle bubble overlapping bottom-left of screen
    let bubbleD = CGFloat(size) * 0.30
    let bubbleRect = CGRect(
        x: CGFloat(size) * 0.19,
        y: CGFloat(size) * 0.21,
        width: bubbleD,
        height: bubbleD
    )
    cg.setFillColor(NSColor.white.cgColor)
    cg.fillEllipse(in: bubbleRect)

    let innerBubble = bubbleRect.insetBy(dx: CGFloat(size) * 0.04, dy: CGFloat(size) * 0.04)
    cg.setFillColor(NSColor(calibratedRed: 0.96, green: 0.24, blue: 0.32, alpha: 1.0).cgColor)
    cg.fillEllipse(in: innerBubble)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let entries: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, px) in entries {
    if let data = renderIcon(size: px) {
        try data.write(to: iconsetURL.appendingPathComponent(filename))
    }
}
