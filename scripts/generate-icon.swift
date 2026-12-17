#!/usr/bin/env swift
import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: generate-icon.swift <output.icns> [source_master.png]\n", stderr)
    exit(2)
}

let outputICNS = URL(fileURLWithPath: CommandLine.arguments[1])
let sourceMasterURL: URL? = CommandLine.arguments.count >= 3
    ? URL(fileURLWithPath: CommandLine.arguments[2])
    : nil

let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("zeus-icon-\(UUID().uuidString)")
let iconsetDir = tempDir.appendingPathComponent("Zeus.iconset")
try FileManager.default.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tempDir) }

/// Builds a continuous Apple HIG macOS superellipse squircle path (exponent ~4.8).
func makeSquirclePath(center: CGPoint, halfWidth a: CGFloat, halfHeight b: CGFloat, exponent n: CGFloat = 4.8, segments: Int = 512) -> CGPath {
    let path = CGMutablePath()
    let power = 2.0 / n
    for i in 0..<segments {
        let theta = (CGFloat(i) / CGFloat(segments)) * (.pi * 2.0)
        let cosT = cos(theta)
        let sinT = sin(theta)
        let x = center.x + a * (cosT >= 0 ? 1 : -1) * pow(abs(cosT), power)
        let y = center.y + b * (sinT >= 0 ? 1 : -1) * pow(abs(sinT), power)
        if i == 0 {
            path.move(to: CGPoint(x: x, y: y))
        } else {
            path.addLine(to: CGPoint(x: x, y: y))
        }
    }
    path.closeSubpath()
    return path
}

/// Detects an opaque squircle artwork on a white canvas, or falls back to centered scaling.
func renderFromMasterImage(url: URL, size: Int) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let master = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        return nil
    }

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

    ctx.interpolationQuality = .high

    // Detect if the source master has a white margin around a dark squircle body.
    let mw = master.width
    let mh = master.height
    var sampleRect = CGRect(x: 0, y: 0, width: mw, height: mh)
    if let probeCtx = CGContext(
        data: nil,
        width: mw,
        height: mh,
        bitsPerComponent: 8,
        bytesPerRow: mw * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) {
        probeCtx.draw(master, in: CGRect(x: 0, y: 0, width: mw, height: mh))
        if let raw = probeCtx.data {
            let ptr = raw.assumingMemoryBound(to: UInt8.self)
            var minX = mw, maxX = 0, minY = mh, maxY = 0
            for y in 0..<mh {
                for x in 0..<mw {
                    let i = (y * mw + x) * 4
                    let luma = (Int(ptr[i]) + Int(ptr[i + 1]) + Int(ptr[i + 2])) / 3
                    if ptr[i + 3] > 200 && luma < 85 {
                        minX = min(minX, x)
                        maxX = max(maxX, x)
                        minY = min(minY, y)
                        maxY = max(maxY, y)
                    }
                }
            }
            if maxX > minX + mw / 3 && maxY > minY + mh / 3 {
                // Trim 3px inward so anti-aliased white border pixels never leak inside the squircle clip.
                let trim = max(2, mw / 340)
                let tx = minX + trim
                let ty = minY + trim
                let tw = max(1, (maxX - minX + 1) - trim * 2)
                let th = max(1, (maxY - minY + 1) - trim * 2)
                sampleRect = CGRect(x: tx, y: ty, width: tw, height: th)
            }
        }
    }

    // Apple HIG macOS Dock card proportions (~80.5% centered squircle + soft transparent Dock shadow).
    let cardSide = s * 0.805
    let cardInset = (s - cardSide) * 0.5
    let squircle = makeSquirclePath(
        center: CGPoint(x: s * 0.5, y: s * 0.5),
        halfWidth: cardSide * 0.5,
        halfHeight: cardSide * 0.5,
        exponent: 4.8
    )

    // 1. Cast genuine alpha Dock drop shadow underneath the opaque squircle base.
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.032,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.36)
    )
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(red: 0.05, green: 0.06, blue: 0.09, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Draw cropped artwork cleanly clipped to the continuous squircle.
    if let cropped = master.cropping(to: sampleRect) {
        ctx.saveGState()
        ctx.addPath(squircle)
        ctx.clip()
        ctx.draw(cropped, in: CGRect(x: cardInset, y: cardInset, width: cardSide, height: cardSide))
        ctx.restoreGState()
    }

    // 3. Subtle specular rim for Dock crispness on light & dark wallpapers.
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setStrokeColor(CGColor(red: 0.72, green: 0.80, blue: 0.88, alpha: 0.16))
    ctx.setLineWidth(max(1.5, s * 0.0025))
    ctx.strokePath()
    ctx.restoreGState()

    return ctx.makeImage()
}

func renderProceduralFallback(size: Int) -> CGImage? {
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

    let cardSide = s * 0.805
    let squircle = makeSquirclePath(
        center: CGPoint(x: s * 0.5, y: s * 0.5),
        halfWidth: cardSide * 0.5,
        halfHeight: cardSide * 0.5
    )

    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * 0.018),
        blur: s * 0.032,
        color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.36)
    )
    ctx.addPath(squircle)
    ctx.setFillColor(CGColor(red: 0.06, green: 0.08, blue: 0.11, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()
    let bgColors = [
        CGColor(red: 0.05, green: 0.07, blue: 0.10, alpha: 1.0),
        CGColor(red: 0.08, green: 0.11, blue: 0.15, alpha: 1.0),
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: s), end: CGPoint(x: s, y: 0), options: [])
    }

    let bolt = CGMutablePath()
    bolt.move(to: CGPoint(x: s * 0.56, y: s * 0.78))
    bolt.addLine(to: CGPoint(x: s * 0.34, y: s * 0.49))
    bolt.addLine(to: CGPoint(x: s * 0.48, y: s * 0.49))
    bolt.addLine(to: CGPoint(x: s * 0.43, y: s * 0.22))
    bolt.addLine(to: CGPoint(x: s * 0.66, y: s * 0.52))
    bolt.addLine(to: CGPoint(x: s * 0.52, y: s * 0.52))
    bolt.closeSubpath()

    ctx.addPath(bolt)
    ctx.clip()
    let boltColors = [
        CGColor(red: 0.85, green: 0.97, blue: 0.34, alpha: 1.0),
        CGColor(red: 0.20, green: 0.86, blue: 0.62, alpha: 1.0),
    ] as CFArray
    if let boltGrad = CGGradient(colorsSpace: colorSpace, colors: boltColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(boltGrad, start: CGPoint(x: s * 0.5, y: s * 0.78), end: CGPoint(x: s * 0.5, y: s * 0.22), options: [])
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

let master: CGImage
if let sourceMasterURL,
   FileManager.default.fileExists(atPath: sourceMasterURL.path),
   let rendered = renderFromMasterImage(url: sourceMasterURL, size: 1024) {
    master = rendered
} else if let fallback = renderProceduralFallback(size: 1024) {
    master = fallback
} else {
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
