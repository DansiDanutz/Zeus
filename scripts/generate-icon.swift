#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output.icns>\n", stderr)
    exit(2)
}

let outputICNS = URL(fileURLWithPath: CommandLine.arguments[1])
let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-icon-\(UUID().uuidString)")
let iconsetDir = tempDir.appendingPathComponent("Zeus.iconset")
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempDir) }

func renderMasterIcon(size: Int) -> CGImage? {
    let s = CGFloat(size)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return nil }

    let inset = s * 0.06
    let cardRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = s * 0.22
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.clip()

    // Deep obsidian gradient backdrop
    let bgColors = [
        CGColor(red: 0.06, green: 0.08, blue: 0.13, alpha: 1.0),
        CGColor(red: 0.11, green: 0.14, blue: 0.21, alpha: 1.0),
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    }

    // Subtle radial electric gold glow behind bolt
    let glowColors = [
        CGColor(red: 0.98, green: 0.75, blue: 0.22, alpha: 0.36),
        CGColor(red: 0.98, green: 0.75, blue: 0.22, alpha: 0.0),
    ] as CFArray
    if let glow = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: [0.0, 1.0]) {
        ctx.drawRadialGradient(
            glow,
            startCenter: CGPoint(x: s * 0.5, y: s * 0.52),
            startRadius: 0,
            endCenter: CGPoint(x: s * 0.5, y: s * 0.52),
            endRadius: s * 0.42,
            options: []
        )
    }
    ctx.restoreGState()

    // Crisp outer gold border highlight
    ctx.saveGState()
    ctx.addPath(cardPath)
    ctx.setStrokeColor(CGColor(red: 0.96, green: 0.74, blue: 0.24, alpha: 0.45))
    ctx.setLineWidth(max(2.0, s * 0.012))
    ctx.strokePath()
    ctx.restoreGState()

    // Sharp metallic Zeus lightning bolt
    let bolt = CGMutablePath()
    bolt.move(to: CGPoint(x: s * 0.56, y: s * 0.80))
    bolt.addLine(to: CGPoint(x: s * 0.32, y: s * 0.49))
    bolt.addLine(to: CGPoint(x: s * 0.48, y: s * 0.49))
    bolt.addLine(to: CGPoint(x: s * 0.42, y: s * 0.20))
    bolt.addLine(to: CGPoint(x: s * 0.69, y: s * 0.53))
    bolt.addLine(to: CGPoint(x: s * 0.52, y: s * 0.53))
    bolt.closeSubpath()

    ctx.saveGState()
    ctx.addPath(bolt)
    ctx.clip()
    let boltColors = [
        CGColor(red: 1.0, green: 0.88, blue: 0.44, alpha: 1.0),
        CGColor(red: 0.94, green: 0.66, blue: 0.10, alpha: 1.0),
    ] as CFArray
    if let boltGrad = CGGradient(colorsSpace: colorSpace, colors: boltColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(boltGrad, start: CGPoint(x: s * 0.5, y: s * 0.82), end: CGPoint(x: s * 0.5, y: s * 0.18), options: [])
    }
    ctx.restoreGState()

    return ctx.makeImage()
}

func savePNG(_ image: CGImage, size: Int, to url: URL) throws {
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        throw NSError(domain: "ZeusIcon", code: 1)
    }
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    guard let scaled = ctx.makeImage() else { throw NSError(domain: "ZeusIcon", code: 2) }
    let rep = NSBitmapImageRep(cgImage: scaled)
    guard let png = rep.representation(using: .png, properties: [:]) else { throw NSError(domain: "ZeusIcon", code: 3) }
    try png.write(to: url)
}

guard let master = renderMasterIcon(size: 1024) else {
    fputs("Failed to render master icon\n", stderr)
    exit(1)
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for (filename, px) in specs {
    try savePNG(master, size: px, to: iconsetDir.appendingPathComponent(filename))
}

try FileManager.default.createDirectory(at: outputICNS.deletingLastPathComponent(), withIntermediateDirectories: true)
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
process.arguments = ["-c", "icns", iconsetDir.path, "-o", outputICNS.path]
try process.run()
process.waitUntilExit()
guard process.terminationStatus == 0 else {
    fputs("iconutil failed with status \(process.terminationStatus)\n", stderr)
    exit(process.terminationStatus)
}
print("Generated \(outputICNS.path)")
