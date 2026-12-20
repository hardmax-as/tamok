// Renders Tamok's app icon "Aurora Crest D4" (design decision, 2026-12-13): Tamokdalen's two-layer valley
// at the bottom under classic two-band northern lights, a focused aurora glow behind a large crisp `>_` prompt
// in the polar night sky, and cursor underscore in aurora green #59E3A7.
// One drawing, two outputs:
// - the iPhone icon, an opaque 1024×1024 sRGB PNG (also used by the website); iOS derives dark and tinted versions;
// - the Mac icon, an Icon Composer bundle whose layers are the same drawing split into background, aurora,
//   valley and prompt. actool turns it into the macOS 26 Liquid Glass icon with dark and tinted versions.
// Run from the repository root: swift scripts/brand/make-icon.swift [iphone-png] [mac-icon]
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let arguments = Array(CommandLine.arguments.dropFirst())
let iphoneIcon = arguments.first ?? "apps/ios/Tamok/Assets.xcassets/AppIcon.appiconset/icon-1024.png"
let macIcon = arguments.dropFirst().first ?? "apps/macos/AppIcon.icon"

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
  CGColor(
    srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
    green: CGFloat((hex >> 8) & 0xFF) / 255,
    blue: CGFloat(hex & 0xFF) / 255,
    alpha: alpha
  )
}

func path(_ build: (CGMutablePath) -> Void) -> CGPath {
  let path = CGMutablePath()
  build(path)
  return path
}

func polygon(_ points: [(CGFloat, CGFloat)]) -> CGPath {
  path { p in
    p.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
    p.closeSubpath()
  }
}

/// The D4 drawing in a 100 × 100 viewBox with y down, back to front.
enum Layer: String, CaseIterable {
  case background, aurora, valley, prompt

  func draw(in context: CGContext) {
    switch self {
    case .background:
      // Polar night sky (#0B1219) with focused aurora glow behind `>_` (cx=62, cy=58, r=44, 0.28 -> 0).
      context.setFillColor(color(0x0B1219))
      context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
      if let space = CGColorSpace(name: CGColorSpace.sRGB),
         let gradient = CGGradient(
           colorsSpace: space,
           colors: [color(0x59E3A7, 0.28), color(0x59E3A7, 0)] as CFArray,
           locations: [0, 1]
         )
      {
        let center = CGPoint(x: 62, y: 58)
        context.drawRadialGradient(
          gradient,
          startCenter: center,
          startRadius: 0,
          endCenter: center,
          endRadius: 44,
          options: []
        )
      }
    case .aurora:
      // Two classic aurora ribbons lifted cleanly above the prompt.
      context.setLineCap(.butt)
      context.addPath(path { p in
        p.move(to: CGPoint(x: -2, y: 16))
        p.addCurve(to: CGPoint(x: 102, y: 12), control1: CGPoint(x: 30, y: 8), control2: CGPoint(x: 64, y: 23))
      })
      context.setStrokeColor(color(0x59E3A7, 0.32))
      context.setLineWidth(6)
      context.strokePath()
      context.addPath(path { p in
        p.move(to: CGPoint(x: -2, y: 21.5))
        p.addCurve(to: CGPoint(x: 102, y: 17.5), control1: CGPoint(x: 34, y: 14), control2: CGPoint(x: 66, y: 27))
      })
      context.setStrokeColor(color(0x59E3A7, 0.82))
      context.setLineWidth(2.5)
      context.strokePath()
    case .valley:
      // Far and near Tamokdalen valley silhouettes anchored cleanly in the bottom third.
      context.addPath(polygon([(0, 100), (0, 74), (22, 66), (50, 90), (78, 66), (100, 74), (100, 100)]))
      context.setFillColor(color(0x1F2C38))
      context.fillPath()
      context.addPath(polygon([(0, 100), (0, 82), (20, 76), (50, 98), (80, 76), (100, 82), (100, 100)]))
      context.setFillColor(color(0x2C3E4E))
      context.fillPath()
    case .prompt:
      // Large, Dock-legible prompt chevron (#F2F8FC) and aurora-green underscore cursor (#59E3A7).
      context.addPath(path { p in
        p.addLines(between: [CGPoint(x: 23, y: 30.5), CGPoint(x: 46, y: 47.5), CGPoint(x: 23, y: 64.5)])
      })
      context.setStrokeColor(color(0xF2F8FC))
      context.setLineWidth(9.2)
      context.setLineCap(.round)
      context.setLineJoin(.round)
      context.strokePath()
      context.addPath(CGPath(
        roundedRect: CGRect(x: 51.5, y: 58, width: 25, height: 8.6),
        cornerWidth: 3.8,
        cornerHeight: 3.8,
        transform: nil
      ))
      context.setFillColor(color(0x59E3A7))
      context.fillPath()
    }
  }
}

/// The iPhone icon is opaque. Mac layers keep their alpha so Liquid Glass can work on each shape.
func render(_ layers: [Layer], opaque: Bool) -> CGImage {
  guard let space = CGColorSpace(name: CGColorSpace.sRGB),
        let context = CGContext(
          data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
          bitmapInfo: opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        )
  else {
    fatalError("no bitmap context")
  }
  context.translateBy(x: 0, y: CGFloat(size))
  context.scaleBy(x: CGFloat(size) / 100, y: -CGFloat(size) / 100)
  context.setShouldAntialias(true)
  context.interpolationQuality = .high
  for layer in layers {
    context.saveGState()
    layer.draw(in: context)
    context.restoreGState()
  }
  guard let image = context.makeImage() else {
    fatalError("no image")
  }
  return image
}

func write(_ image: CGImage, to output: String) {
  guard let destination = CGImageDestinationCreateWithURL(
    URL(fileURLWithPath: output) as CFURL, UTType.png.identifier as CFString, 1, nil
  ) else {
    fatalError("cannot write \(output)")
  }
  CGImageDestinationAddImage(destination, image, nil)
  guard CGImageDestinationFinalize(destination) else {
    fatalError("cannot write \(output)")
  }
  print("wrote \(output)")
}

write(render(Layer.allCases, opaque: true), to: iphoneIcon)

/// Icon Composer lists groups front to back. The background stays flat; the shapes in front get glass.
let assets = macIcon + "/Assets"
try? FileManager.default.removeItem(atPath: assets)
try FileManager.default.createDirectory(atPath: assets, withIntermediateDirectories: true)
for layer in Layer.allCases {
  write(render([layer], opaque: layer == .background), to: assets + "/" + layer.rawValue + ".png")
}

let groups: [[String: Any]] = Layer.allCases.reversed().map { layer in
  let glass = layer != .background
  return [
    "layers": [["glass": glass, "image-name": layer.rawValue + ".png", "name": layer.rawValue]],
    "shadow": ["kind": glass ? "neutral" : "none", "opacity": 0.5],
    "specular": glass,
    "translucency": ["enabled": false, "value": 0.5],
  ]
}

let document: [String: Any] = ["groups": groups, "supported-platforms": ["squares": ["macOS"]]]
let json = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys])
try (json + Data("\n".utf8)).write(to: URL(fileURLWithPath: macIcon).appending(path: "icon.json"))
print("wrote \(macIcon)/icon.json")
