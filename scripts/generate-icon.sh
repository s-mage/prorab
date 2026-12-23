#!/usr/bin/env bash
set -euo pipefail

# Generates assets/AppIcon.icns directly from assets/icon.svg using CoreGraphics + ImageIO.
# Re-run whenever assets/icon.svg is updated.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

swift - "${ROOT_DIR}/assets/icon.svg" "${ROOT_DIR}/assets/AppIcon.icns" "${1:-}" <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 3 else {
    fputs("Usage: generate-icon <svg-path> <output-icns> [preview-png]\n", stderr)
    exit(2)
}

let svgPath = args[1]
let outIcnsURL = URL(fileURLWithPath: args[2])
let previewPath = args.count >= 4 ? args[3] : ""
let svgText = try String(contentsOfFile: svgPath, encoding: .utf8)

// Parse viewBox="minX minY width height"
let viewBoxRegex = try NSRegularExpression(pattern: #"viewBox="([0-9.eE+-]+)\s+([0-9.eE+-]+)\s+([0-9.eE+-]+)\s+([0-9.eE+-]+)""#)
let fullRange = NSRange(svgText.startIndex..<svgText.endIndex, in: svgText)
let svgW: CGFloat
let svgH: CGFloat
if let vbMatch = viewBoxRegex.firstMatch(in: svgText, range: fullRange),
   let wRange = Range(vbMatch.range(at: 3), in: svgText),
   let hRange = Range(vbMatch.range(at: 4), in: svgText),
   let wVal = Double(svgText[wRange]),
   let hVal = Double(svgText[hRange])
{
    svgW = CGFloat(wVal)
    svgH = CGFloat(hVal)
} else {
    svgW = 213.0
    svgH = 214.0
}

let regex = try NSRegularExpression(pattern: #"<path[^>]*d="([^"]+)"[^>]*fill="([^"]+)"[^>]*>"#)
let matches = regex.matches(in: svgText, range: fullRange)

struct Layer {
    let d: String
    let color: CGColor
}

func parseHex(_ hex: String) -> CGColor {
    let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    let value = UInt64(cleaned, radix: 16) ?? 0
    let r = CGFloat((value >> 16) & 0xFF) / 255.0
    let g = CGFloat((value >> 8) & 0xFF) / 255.0
    let b = CGFloat(value & 0xFF) / 255.0
    return CGColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
}

let layers: [Layer] = matches.compactMap { match in
    guard let dRange = Range(match.range(at: 1), in: svgText),
          let fillRange = Range(match.range(at: 2), in: svgText) else { return nil }
    return Layer(d: String(svgText[dRange]), color: parseHex(String(svgText[fillRange])))
}

func parseSVGPath(_ data: String, transform: CGAffineTransform) -> CGPath {
    let path = CGMutablePath()
    var index = data.startIndex
    var current = CGPoint.zero
    var lastOp: Character = "M"

    func skipSep() {
        while index < data.endIndex, data[index].isWhitespace || data[index] == "," {
            index = data.index(after: index)
        }
    }

    func readNum() -> CGFloat? {
        skipSep()
        guard index < data.endIndex else { return nil }
        let start = index
        if data[index] == "-" || data[index] == "+" {
            index = data.index(after: index)
        }
        var hasDot = false
        while index < data.endIndex {
            let ch = data[index]
            if ch.isNumber {
                index = data.index(after: index)
            } else if ch == "." && !hasDot {
                hasDot = true
                index = data.index(after: index)
            } else {
                break
            }
        }
        if index < data.endIndex, data[index] == "e" || data[index] == "E" {
            let expIndex = data.index(after: index)
            if expIndex < data.endIndex {
                index = expIndex
                if data[index] == "-" || data[index] == "+" {
                    index = data.index(after: index)
                }
                while index < data.endIndex, data[index].isNumber {
                    index = data.index(after: index)
                }
            }
        }
        guard index > start, let v = Double(data[start..<index]) else { return nil }
        return CGFloat(v)
    }

    while index < data.endIndex {
        skipSep()
        guard index < data.endIndex else { break }
        let ch = data[index]
        if ch.isLetter {
            lastOp = ch
            index = data.index(after: index)
            if ch == "Z" || ch == "z" {
                path.closeSubpath()
                continue
            }
        }
        switch lastOp {
        case "M":
            guard let x = readNum(), let y = readNum() else { return path }
            current = CGPoint(x: x, y: y)
            path.move(to: current, transform: transform)
            lastOp = "L"
        case "L":
            guard let x = readNum(), let y = readNum() else { return path }
            current = CGPoint(x: x, y: y)
            path.addLine(to: current, transform: transform)
        case "H":
            guard let x = readNum() else { return path }
            current = CGPoint(x: x, y: current.y)
            path.addLine(to: current, transform: transform)
        case "V":
            guard let y = readNum() else { return path }
            current = CGPoint(x: current.x, y: y)
            path.addLine(to: current, transform: transform)
        case "C":
            guard let x1 = readNum(), let y1 = readNum(),
                  let x2 = readNum(), let y2 = readNum(),
                  let x = readNum(), let y = readNum() else { return path }
            current = CGPoint(x: x, y: y)
            path.addCurve(
                to: current,
                control1: CGPoint(x: x1, y: y1),
                control2: CGPoint(x: x2, y: y2),
                transform: transform
            )
        default:
            return path
        }
    }
    return path
}

func renderPNGData(pixels: Int) -> Data {
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fputs("Failed to create CGContext\n", stderr)
        exit(1)
    }

    let s = CGFloat(pixels) / 1024.0
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    // macOS squircle geometry (824x824 centered inside 1024x1024 canvas).
    let tileRect = CGRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let corner = 185 * s
    let tilePath = CGPath(roundedRect: tileRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    // Subtle macOS icon drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12 * s), blur: 24 * s, color: CGColor(gray: 0, alpha: 0.22))
    ctx.addPath(tilePath)
    ctx.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle and draw the full-bleed square artwork edge-to-edge inside the tile.
    ctx.saveGState()
    ctx.addPath(tilePath)
    ctx.clip()

    let maxBox: CGFloat = 824.0 * s
    let scale = min(maxBox / svgW, maxBox / svgH)
    let targetW = svgW * scale
    let targetH = svgH * scale
    let originX = (CGFloat(pixels) - targetW) / 2.0
    let originY = (CGFloat(pixels) - targetH) / 2.0

    let transform = CGAffineTransform(
        a: scale, b: 0,
        c: 0, d: -scale,
        tx: originX, ty: CGFloat(pixels) - originY
    )

    for layer in layers {
        let cgPath = parseSVGPath(layer.d, transform: transform)
        ctx.addPath(cgPath)
        ctx.setFillColor(layer.color)
        ctx.fillPath(using: .evenOdd)
    }
    ctx.restoreGState()

    // Subtle warm hairline border so the white tile stays crisp on light desktops.
    ctx.addPath(tilePath)
    ctx.setStrokeColor(CGColor(srgbRed: 0.86, green: 0.83, blue: 0.76, alpha: 0.9))
    ctx.setLineWidth(max(1.0, 3.0 * s))
    ctx.strokePath()

    let data = NSMutableData()
    guard let image = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil)
    else {
        fputs("Failed to encode PNG\n", stderr)
        exit(1)
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else {
        fputs("Failed to finalize PNG\n", stderr)
        exit(1)
    }
    return data as Data
}

// Apple ICNS container with PNG-compressed icon representations across all macOS scales.
let entries: [(String, Int)] = [
    ("icp4", 16),
    ("ic11", 32),
    ("icp5", 32),
    ("ic12", 64),
    ("ic07", 128),
    ("ic13", 256),
    ("ic08", 256),
    ("ic14", 512),
    ("ic09", 512),
    ("ic10", 1024),
]

var pngBySize: [Int: Data] = [:]
for (_, px) in entries where pngBySize[px] == nil {
    pngBySize[px] = renderPNGData(pixels: px)
}

if !previewPath.isEmpty, let previewData = pngBySize[512] {
    try previewData.write(to: URL(fileURLWithPath: previewPath))
}

var body = Data()
for (tag, px) in entries {
    guard let png = pngBySize[px] else { continue }
    body.append(contentsOf: tag.utf8)
    var chunkSize = UInt32(8 + png.count).bigEndian
    withUnsafeBytes(of: &chunkSize) { body.append(contentsOf: $0) }
    body.append(png)
}

var icns = Data()
icns.append(contentsOf: "icns".utf8)
var totalSize = UInt32(8 + body.count).bigEndian
withUnsafeBytes(of: &totalSize) { icns.append(contentsOf: $0) }
icns.append(body)

try FileManager.default.createDirectory(at: outIcnsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try icns.write(to: outIcnsURL, options: .atomic)
print("Generated: \(outIcnsURL.path) (\(icns.count) bytes)")
SWIFT
