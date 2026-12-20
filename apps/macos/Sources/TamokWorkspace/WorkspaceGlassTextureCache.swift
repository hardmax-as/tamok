import AppKit
import CoreGraphics

/// Pre-renders static aurora and reeded glass textures once offscreen into a cached `CGImage` (`TAM-266`).
/// Rebuilt only on cache miss (at most 3 x 5 x 3 = 45 static images); zero per-frame CPU/GPU cost when idle.
final class WorkspaceGlassTextureCache {
  struct Key: Hashable, Sendable {
    let backdrop: WorkspaceBackdrop
    let style: WorkspaceGlassStyle
    let region: WorkspaceGlassRegion
  }

  static let shared = WorkspaceGlassTextureCache()
  private var images: [Key: NSImage] = [:]
  private(set) var renderCount = 0

  func image(for backdrop: WorkspaceBackdrop, style: WorkspaceGlassStyle, region: WorkspaceGlassRegion) -> NSImage {
    let key = Key(backdrop: backdrop, style: style, region: region)
    if let cached = images[key] {
      return cached
    }
    let size = Self.textureSize(for: style)
    let rendered = Self.render(key: key, width: size.width, height: size.height)
    images[key] = rendered
    renderCount += 1
    return rendered
  }

  /// Smooth gradients upscale cleanly from 128x128; vertical reeded flutes are uniform vertically so 256x32 keeps
  /// exact horizontal flute sharpness at 1/8 the bitmap memory.
  static func textureSize(for style: WorkspaceGlassStyle) -> (width: Int, height: Int) {
    switch style {
    case .reededAuroraGlass:
      (width: 256, height: 32)
    case .subtleStep, .monolithGlass, .auroraVeil, .auroraCrown:
      (width: 128, height: 128)
    }
  }

  func clear() {
    images.removeAll()
    renderCount = 0
  }

  static func render(key: Key, width: Int, height: Int) -> NSImage {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          )
    else {
      return NSImage(size: NSSize(width: width, height: height))
    }
    let rect = CGRect(x: 0, y: 0, width: width, height: height)
    drawBaseTint(in: context, rect: rect, key: key, space: space)
    drawStyleLayer(in: context, rect: rect, key: key, space: space)
    guard let cgImage = context.makeImage() else {
      return NSImage(size: NSSize(width: width, height: height))
    }
    return NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
  }

  private static func drawBaseTint(in ctx: CGContext, rect: CGRect, key: Key, space: CGColorSpace) {
    let isSidebar = key.region != .main
    let stepDelta: CGFloat = key.style == .monolithGlass ? 0 : (isSidebar ? 0.08 : 0)
    switch key.backdrop {
    case .tamokdalen:
      let top = cgColor(space, 0.05, 0.11, 0.17, 0.46 + stepDelta)
      let bottom = cgColor(space, 0.03, 0.06, 0.10, 0.56 + stepDelta)
      drawLinear(ctx, space, [top, bottom], from: CGPoint(x: 0, y: rect.maxY), to: CGPoint(x: 0, y: 0))
      let aurora = cgColor(space, 0.16, 0.72, 0.56, isSidebar ? 0.14 : 0.10)
      let clear = cgColor(space, 0.16, 0.72, 0.56, 0)
      drawRadial(
        ctx, space, [aurora, clear],
        center: CGPoint(x: rect.width * 0.78, y: rect.height * 0.88),
        radius: rect.width * 0.92
      )
    case .dark:
      let alpha = 0.40 + stepDelta
      ctx.setFillColor(cgColor(space, 0.04, 0.05, 0.06, alpha))
      ctx.fill(rect)
    case .light:
      let top = cgColor(space, 0.96, 0.97, 0.99, 0.42 + stepDelta * 0.6)
      let bottom = cgColor(space, 0.91, 0.93, 0.96, 0.48 + stepDelta * 0.6)
      drawLinear(ctx, space, [top, bottom], from: CGPoint(x: 0, y: rect.maxY), to: CGPoint(x: 0, y: 0))
    }
  }

  private static func drawStyleLayer(in ctx: CGContext, rect: CGRect, key: Key, space: CGColorSpace) {
    let light = key.backdrop == .light
    let isSidebar = key.region != .main
    switch key.style {
    case .subtleStep:
      if isSidebar {
        drawSubtleStepSidebar(in: ctx, rect: rect, light: light, space: space)
      }
    case .monolithGlass:
      break
    case .auroraVeil:
      let strength: CGFloat = isSidebar ? (light ? 0.14 : 0.18) : (light ? 0.06 : 0.08)
      let emerald = cgColor(space, 0.18, 0.80, 0.60, strength)
      let glacier = cgColor(space, 0.22, 0.62, 0.82, strength * 0.65)
      let clear = cgColor(space, 0.18, 0.80, 0.60, 0)
      drawLinear(
        ctx, space, [emerald, glacier, clear],
        from: CGPoint(x: 0, y: rect.maxY), to: CGPoint(x: rect.maxX, y: rect.height * 0.15)
      )
    case .auroraCrown:
      let strength: CGFloat = light ? 0.16 : 0.24
      let crown = cgColor(space, 0.20, 0.84, 0.62, strength)
      let cyan = cgColor(space, 0.25, 0.68, 0.86, strength * 0.55)
      let clear = cgColor(space, 0.20, 0.84, 0.62, 0)
      drawLinear(
        ctx, space, [crown, cyan, clear],
        from: CGPoint(x: rect.midX, y: rect.maxY), to: CGPoint(x: rect.midX, y: rect.height * 0.66)
      )
    case .reededAuroraGlass:
      drawReededAurora(in: ctx, rect: rect, light: light, isSidebar: isSidebar, space: space)
    }
  }

  private static func drawSubtleStepSidebar(
    in ctx: CGContext, rect: CGRect, light: Bool, space: CGColorSpace
  ) {
    if light {
      ctx.setFillColor(cgColor(space, 0.14, 0.21, 0.30, 0.065))
      ctx.fill(rect)
    }
    let edge = light ? cgColor(space, 0.12, 0.18, 0.26, 0.075) : cgColor(space, 1, 1, 1, 0.04)
    let clear = cgColor(space, 0, 0, 0, 0)
    drawLinear(
      ctx,
      space,
      [edge, clear],
      from: CGPoint(x: 0, y: rect.maxY),
      to: CGPoint(x: 0, y: rect.height * (light ? 0.45 : 0.5))
    )
  }

  private static func drawReededAurora(
    in ctx: CGContext, rect: CGRect, light: Bool, isSidebar: Bool, space: CGColorSpace
  ) {
    let flutes = 24
    let fluteWidth = rect.width / CGFloat(flutes)
    let stripePeak: CGFloat = isSidebar ? (light ? 0.09 : 0.075) : (light ? 0.04 : 0.03)
    for index in 0 ..< flutes {
      let x = CGFloat(index) * fluteWidth
      let highlight = light
        ? cgColor(space, 0.10, 0.22, 0.20, stripePeak)
        : cgColor(space, 0.72, 0.96, 0.88, stripePeak)
      let mid = cgColor(space, 0, 0, 0, 0)
      drawLinear(
        ctx, space, [highlight, mid, highlight],
        from: CGPoint(x: x, y: 0), to: CGPoint(x: x + fluteWidth, y: 0)
      )
    }
    if isSidebar {
      let rim = cgColor(space, 0.20, 0.82, 0.62, light ? 0.11 : 0.14)
      let clear = cgColor(space, 0.20, 0.82, 0.62, 0)
      drawLinear(ctx, space, [rim, clear], from: CGPoint(x: rect.maxX, y: 0), to: CGPoint(x: rect.width * 0.72, y: 0))
    }
  }

  private static func cgColor(
    _ space: CGColorSpace,
    _ r: CGFloat,
    _ g: CGFloat,
    _ b: CGFloat,
    _ a: CGFloat
  ) -> CGColor {
    CGColor(colorSpace: space, components: [r, g, b, a]) ?? CGColor(gray: 0, alpha: a)
  }

  private static func drawLinear(
    _ ctx: CGContext, _ space: CGColorSpace, _ colors: [CGColor], from start: CGPoint, to end: CGPoint
  ) {
    guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil) else { return }
    ctx.drawLinearGradient(gradient, start: start, end: end, options: [])
  }

  private static func drawRadial(
    _ ctx: CGContext, _ space: CGColorSpace, _ colors: [CGColor], center: CGPoint, radius: CGFloat
  ) {
    guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil) else { return }
    ctx.drawRadialGradient(
      gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: []
    )
  }
}
