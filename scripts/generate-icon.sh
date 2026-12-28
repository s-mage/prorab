#!/usr/bin/env bash
set -euo pipefail

# Generates macOS app icons from assets/icon.svg:
#   - assets/AppIcon.icon  (Icon Composer bundle with automatic light/dark/clear/tinted system background)
#   - assets/AppIcon.icns  (legacy macOS 14/15 fallback icon via CoreGraphics + ImageIO)
#   - assets/Assets.car    (compiled asset catalog when Xcode actool is initialized)
#
# Re-run whenever assets/icon.svg is updated.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ICON_SVG="${ROOT_DIR}/assets/icon.svg"
ICON_COMPOSER_BUNDLE="${ROOT_DIR}/assets/AppIcon.icon"
OUT_ICNS="${ROOT_DIR}/assets/AppIcon.icns"
OUT_CAR="${ROOT_DIR}/assets/Assets.car"
PREVIEW_PNG="${1:-}"

SWIFT_CACHE_DIR="$(mktemp -d /tmp/prorab-icon-swift-cache.XXXXXX)"
trap 'rm -rf "${SWIFT_CACHE_DIR}"' EXIT

swift -module-cache-path "${SWIFT_CACHE_DIR}" - "${ICON_SVG}" "${OUT_ICNS}" "${ICON_COMPOSER_BUNDLE}" "${PREVIEW_PNG}" <<'SWIFT'
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 4 else {
    fputs("Usage: generate-icon <svg-path> <output-icns> <output-icon-bundle> [preview-png]\n", stderr)
    exit(2)
}

let svgPath = args[1]
let outIcnsURL = URL(fileURLWithPath: args[2])
let outIconBundleURL = URL(fileURLWithPath: args[3])
let previewPath = args.count >= 5 ? args[4] : ""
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
    svgW = 230.0
    svgH = 230.0
}

func extractAttribute(_ name: String, from tag: String) -> String? {
    let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: name) + #"="([^"]+)""#
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..<tag.endIndex, in: tag)),
          let range = Range(match.range(at: 1), in: tag)
    else {
        return nil
    }
    return String(tag[range])
}

func parseHex(_ hex: String) -> CGColor {
    let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    let value = UInt64(cleaned, radix: 16) ?? 0
    let r = CGFloat((value >> 16) & 0xFF) / 255.0
    let g = CGFloat((value >> 8) & 0xFF) / 255.0
    let b = CGFloat(value & 0xFF) / 255.0
    return CGColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
}

enum PaintKind {
    case fill(hex: String, color: CGColor)
    case stroke(hex: String, color: CGColor, width: CGFloat, lineCap: CGLineCap)
}

struct Layer {
    let d: String
    let paint: PaintKind
}

let pathTagRegex = try NSRegularExpression(pattern: #"<path\b[^>]*>"#)
let pathTagMatches = pathTagRegex.matches(in: svgText, range: fullRange)

let layers: [Layer] = pathTagMatches.compactMap { match in
    guard let tagRange = Range(match.range, in: svgText) else { return nil }
    let tag = String(svgText[tagRange])
    guard let d = extractAttribute("d", from: tag) else { return nil }
    if let fillHex = extractAttribute("fill", from: tag), fillHex.lowercased() != "none" {
        return Layer(d: d, paint: .fill(hex: fillHex, color: parseHex(fillHex)))
    }
    if let strokeHex = extractAttribute("stroke", from: tag), strokeHex.lowercased() != "none" {
        let width = extractAttribute("stroke-width", from: tag).flatMap(Double.init).map { CGFloat($0) } ?? 1.0
        let capName = extractAttribute("stroke-linecap", from: tag)?.lowercased() ?? "butt"
        let lineCap: CGLineCap
        switch capName {
        case "round": lineCap = .round
        case "square": lineCap = .square
        default: lineCap = .butt
        }
        return Layer(d: d, paint: .stroke(hex: strokeHex, color: parseHex(strokeHex), width: width, lineCap: lineCap))
    }
    return nil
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

func serializeCGPathToSVG(_ cgPath: CGPath) -> String {
    func fmt(_ v: CGFloat) -> String {
        let s = String(format: "%.3f", Double(v))
        guard s.contains(".") else { return s }
        var trimmed = s
        while trimmed.hasSuffix("0") { trimmed.removeLast() }
        if trimmed.hasSuffix(".") { trimmed.removeLast() }
        return trimmed == "-0" ? "0" : trimmed
    }

    var out = ""
    cgPath.applyWithBlock { elemPtr in
        let elem = elemPtr.pointee
        let pts = elem.points
        switch elem.type {
        case .moveToPoint:
            out += "M\(fmt(pts[0].x)) \(fmt(pts[0].y))"
        case .addLineToPoint:
            out += "L\(fmt(pts[0].x)) \(fmt(pts[0].y))"
        case .addQuadCurveToPoint:
            out += "Q\(fmt(pts[0].x)) \(fmt(pts[0].y)) \(fmt(pts[1].x)) \(fmt(pts[1].y))"
        case .addCurveToPoint:
            out += "C\(fmt(pts[0].x)) \(fmt(pts[0].y)) \(fmt(pts[1].x)) \(fmt(pts[1].y)) \(fmt(pts[2].x)) \(fmt(pts[2].y))"
        case .closeSubpath:
            out += "Z"
        @unknown default:
            break
        }
    }
    return out
}

// 1. Write Icon Composer .icon bundle (system light/dark automatic background, crisp filled vector layers).
//    In Icon Composer `groups[].layers` is front-to-back, and stroked paths are converted to closed filled
//    outlines so Liquid Glass renders clean edges with no open-path chord artifacts.
let fm = FileManager.default
let assetsDirURL = outIconBundleURL.appendingPathComponent("Assets", isDirectory: true)
try? fm.removeItem(at: outIconBundleURL)
try fm.createDirectory(at: assetsDirURL, withIntermediateDirectories: true)

struct ComposerLayer {
    let name: String
    let fileName: String
    let d: String
    let fillHex: String
    let zRank: Int // higher renders closer to front
}

var composerLayers: [ComposerLayer] = []
for (idx, layer) in layers.enumerated() {
    switch layer.paint {
    case let .fill(hex, _):
        let isWedge = hex.uppercased() == "#F6EBCD"
        let name = isWedge ? "wedge" : (idx == layers.count - 1 ? "wordmark" : "layer-\(idx)")
        composerLayers.append(
            ComposerLayer(
                name: name,
                fileName: "\(name).svg",
                d: layer.d,
                fillHex: hex,
                zRank: isWedge ? 1 : 2
            )
        )
    case let .stroke(hex, _, width, lineCap):
        let rawPath = parseSVGPath(layer.d, transform: .identity)
        let outlined = rawPath.copy(strokingWithWidth: width, lineCap: lineCap, lineJoin: .miter, miterLimit: 10.0)
        let outlinedD = serializeCGPathToSVG(outlined)
        let name = "handle"
        composerLayers.append(
            ComposerLayer(
                name: name,
                fileName: "\(name).svg",
                d: outlinedD,
                fillHex: hex,
                zRank: 0
            )
        )
    }
}

// Front-to-back order for Icon Composer: wordmark (top), wedge (middle), handle (tucked cleanly underneath).
let orderedComposerLayers = composerLayers.sorted { $0.zRank > $1.zRank }
let vbWStr = svgW.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(svgW))" : "\(svgW)"
let vbHStr = svgH.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(svgH))" : "\(svgH)"

for item in orderedComposerLayers {
    let layerSVG = """
    <svg width="1024" height="1024" viewBox="0 0 \(vbWStr) \(vbHStr)" fill="none" xmlns="http://www.w3.org/2000/svg">
    <path d="\(item.d)" fill="\(item.fillHex)"/>
    </svg>
    """
    try layerSVG.write(
        to: assetsDirURL.appendingPathComponent(item.fileName),
        atomically: true,
        encoding: .utf8
    )
}

let jsonLayerEntries = orderedComposerLayers.map { item in
    """
            {
              "image-name" : "\(item.fileName)",
              "name" : "\(item.name)"
            }
    """
}.joined(separator: ",\n")

let iconJSON = """
{
  "fill" : "automatic",
  "groups" : [
    {
      "layers" : [
\(jsonLayerEntries)
      ]
    }
  ],
  "supported-platforms" : {
    "squares" : [
      "macOS"
    ]
  }
}
"""
try (iconJSON + "\n").write(
    to: outIconBundleURL.appendingPathComponent("icon.json"),
    atomically: true,
    encoding: .utf8
)
print("Generated: \(outIconBundleURL.path)")

// 2. Render legacy macOS squircle AppIcon.icns for macOS 14/15 and non-AssetCatalog callers.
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

    // Draw back-to-front: handle first, then wedge, then wordmark.
    for item in orderedComposerLayers.reversed() {
        let cgPath = parseSVGPath(item.d, transform: transform)
        ctx.addPath(cgPath)
        ctx.setFillColor(parseHex(item.fillHex))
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

try fm.createDirectory(at: outIcnsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try icns.write(to: outIcnsURL, options: .atomic)
print("Generated: \(outIcnsURL.path) (\(icns.count) bytes)")
SWIFT

# 3. Compile Assets.car from assets/AppIcon.icon when Xcode's actool is available and initialized.
if command -v xcrun >/dev/null 2>&1 && xcrun --find actool >/dev/null 2>&1; then
    if xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then
        ACTOOL_OUT="$(mktemp -d /tmp/prorab-actool.XXXXXX)"
        if xcrun actool \
            --compile "${ACTOOL_OUT}" \
            --platform macosx \
            --target-device mac \
            --minimum-deployment-target 14.0 \
            --app-icon AppIcon \
            --output-partial-info-plist "${ACTOOL_OUT}/partial.plist" \
            "${ICON_COMPOSER_BUNDLE}" >/dev/null 2>&1 && [[ -f "${ACTOOL_OUT}/Assets.car" ]]
        then
            cp "${ACTOOL_OUT}/Assets.car" "${OUT_CAR}"
            echo "Generated: ${OUT_CAR} ($(wc -c < "${OUT_CAR}" | tr -d ' ') bytes)"
        else
            echo "Note: actool failed to compile ${OUT_CAR}." >&2
        fi
        rm -rf "${ACTOOL_OUT}"
    else
        echo "Note: skipped compiling ${OUT_CAR} (Xcode first-launch setup is pending: run 'sudo xcodebuild -license accept' and 'xcodebuild -runFirstLaunch')." >&2
    fi
fi
