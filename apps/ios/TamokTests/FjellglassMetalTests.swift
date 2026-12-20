import Metal
import SwiftUI
@testable import Tamok
import Testing

/// The Fjellglass shaders compiled and run on the Simulator's GPU. The contrast of text over the glass rests on
/// the scene being clamped to the mood's range, so these tests render real frames and check every pixel.
@Suite(.timeLimit(.minutes(5)))
struct FjellglassMetalTests {
  static let size = CGSize(width: 160, height: 90)

  @Test func theShaderSourceCompilesAtRuntime() {
    #expect(FjellglassMetal.shared != nil)
  }

  @Test(arguments: Fjellglass.Mood.allCases)
  func theSceneStaysInsideTheMoodsRange(mood: Fjellglass.Mood) throws {
    let pixels = try Self.render { metal, buffer, target in
      let uniforms = SceneUniforms(
        mood: mood, origin: .zero, sceneSize: Self.size, scale: 1, time: 47, wash: 0, lift: Fjellglass.glassLift
      )
      metal.encodeScene(buffer, into: FjellglassMetal.pass(to: target), uniforms: uniforms)
    }
    Self.expectInside(pixels, mood.sceneRange)
    // Not a flat fill: sky, aurora or sun and ridges differ by more than a few levels.
    #expect((pixels.max() ?? 0) - (pixels.min() ?? 0) > 40)
  }

  @Test(arguments: Fjellglass.Mood.allCases)
  func theGlassStaysInsideTheMoodsRangeWithALens(mood: Fjellglass.Mood) throws {
    let pixels = try Self.render { metal, buffer, target in
      guard let scene = metal.makeSceneTexture(width: Int(Self.size.width), height: Int(Self.size.height)) else {
        return
      }
      let sceneUniforms = SceneUniforms(
        mood: mood, origin: .zero, sceneSize: Self.size, scale: 1, time: 47, wash: 0, lift: Fjellglass.glassLift
      )
      metal.encodeScene(buffer, into: FjellglassMetal.pass(to: scene), uniforms: sceneUniforms)
      let glass = GlassUniforms(
        mood: mood, viewSize: Self.size, lens: CGPoint(x: 80, y: 45), lensOn: 1, scale: 1, time: 47
      )
      metal.encodeGlass(buffer, into: FjellglassMetal.pass(to: target), scene: scene, uniforms: glass)
    }
    Self.expectInside(pixels, mood.sceneRange)
    // Capture the GPU output directly. The layer renderer used for SwiftUI snapshots omits MTKView.
    let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
    let image = try #require(CGImage(
      width: Int(Self.size.width), height: Int(Self.size.height), bitsPerComponent: 8, bitsPerPixel: 24,
      bytesPerRow: Int(Self.size.width) * 3, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil,
      shouldInterpolate: false, intent: .defaultIntent
    ))
    TamokSnapshot.assert(
      Image(decorative: image, scale: 1).interpolation(.none), named: mood.rawValue,
      appearance: mood == .daggry ? .light : .dark, width: Self.size.width, height: Self.size.height
    )
  }

  @Test func nightIsDarkerThanDawn() throws {
    func mean(_ mood: Fjellglass.Mood) throws -> Double {
      let pixels = try Self.render { metal, buffer, target in
        let uniforms = SceneUniforms(
          mood: mood, origin: .zero, sceneSize: Self.size, scale: 1, time: 47, wash: 0, lift: Fjellglass.glassLift
        )
        metal.encodeScene(buffer, into: FjellglassMetal.pass(to: target), uniforms: uniforms)
      }
      return Double(pixels.reduce(0) { $0 + Int($1) }) / Double(pixels.count)
    }
    #expect(try mean(.polarnatt) < mean(.daggry) - 60)
  }

  // MARK: - Helpers

  /// Renders into a BGRA texture the size of `size` and returns RGB bytes.
  static func render(
    _ encode: (FjellglassMetal, any MTLCommandBuffer, any MTLTexture) -> Void
  ) throws -> [UInt8] {
    let metal = try #require(FjellglassMetal.shared)
    let width = Int(size.width)
    let height = Int(size.height)
    let target = try #require(metal.makeSceneTexture(width: width, height: height, format: .bgra8Unorm))
    let readback = try #require(metal.device.makeBuffer(length: width * height * 4, options: .storageModeShared))
    let buffer = try #require(metal.queue.makeCommandBuffer())
    encode(metal, buffer, target)
    let blit = try #require(buffer.makeBlitCommandEncoder())
    blit.copy(
      from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
      sourceSize: MTLSize(width: width, height: height, depth: 1), to: readback, destinationOffset: 0,
      destinationBytesPerRow: width * 4, destinationBytesPerImage: width * height * 4
    )
    blit.endEncoding()
    buffer.commit()
    buffer.waitUntilCompleted()
    let start = readback.contents().assumingMemoryBound(to: UInt8.self)
    let bytes = UnsafeBufferPointer(start: start, count: width * height * 4)
    return stride(from: 0, to: bytes.count, by: 4).flatMap { [bytes[$0 + 2], bytes[$0 + 1], bytes[$0]] }
  }

  static func expectInside(_ pixels: [UInt8], _ range: ClosedRange<Double>) {
    // One level of slack for 8-bit rounding.
    let low = Int((range.lowerBound * 255).rounded(.down)) - 1
    let high = Int((range.upperBound * 255).rounded(.up)) + 1
    let outside = pixels.filter { Int($0) < low || Int($0) > high }
    #expect(outside.isEmpty, "\(outside.count) channels outside \(low)…\(high), e.g. \(outside.prefix(5))")
  }
}
