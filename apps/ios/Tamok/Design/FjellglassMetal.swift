import Metal
import simd
import UIKit

/// `SceneUniforms` in `FjellglassShaderSource`, field for field (float4 first, so Swift and Metal agree on the
/// 64-byte layout).
nonisolated struct SceneUniforms: Equatable, Sendable {
  /// The page colour (rgb) and how much of it is washed over the scene (a).
  var wash: SIMD4<Float>
  /// This view's origin in the scene, in points.
  var origin: SIMD2<Float>
  var sceneSize: SIMD2<Float>
  var range: SIMD2<Float>
  /// Target pixels per point.
  var scale: Float
  var time: Float
  var night: Float
  var lift: Float

  init(
    mood: Fjellglass.Mood, origin: CGPoint, sceneSize: CGSize, scale: CGFloat, time: Float, wash: Double,
    lift: Float
  ) {
    let page = Palette.Token.page.uiColor.resolvedColor(with: mood.traits)
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    page.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    self.wash = SIMD4(Float(red), Float(green), Float(blue), Float(wash))
    self.origin = SIMD2(Float(origin.x), Float(origin.y))
    self.sceneSize = SIMD2(Float(max(sceneSize.width, 1)), Float(max(sceneSize.height, 1)))
    range = SIMD2(Float(mood.sceneRange.lowerBound), Float(mood.sceneRange.upperBound))
    self.scale = Float(scale)
    self.time = time
    night = mood.night
    self.lift = lift
  }
}

/// `GlassUniforms` in `FjellglassShaderSource`, field for field.
nonisolated struct GlassUniforms: Equatable, Sendable {
  var viewSize: SIMD2<Float>
  var lens: SIMD2<Float>
  var range: SIMD2<Float>
  var time: Float
  var rib: Float
  var lensOn: Float
  var sigma: Float
  var bend: Float
  var clearing: Float
  var scale: Float

  init(mood: Fjellglass.Mood, viewSize: CGSize, lens: CGPoint, lensOn: Double, scale: CGFloat, time: Float) {
    self.viewSize = SIMD2(Float(max(viewSize.width, 1)), Float(max(viewSize.height, 1)))
    self.lens = SIMD2(Float(lens.x), Float(lens.y))
    range = SIMD2(Float(mood.sceneRange.lowerBound), Float(mood.sceneRange.upperBound))
    self.time = time
    rib = Float(ReededGlass.ribWidth(forWidth: viewSize.width))
    self.lensOn = Float(lensOn)
    sigma = Float(ReededGlass.lensSigma(forWidth: viewSize.width))
    bend = Float(ReededGlass.bend)
    clearing = Float(ReededGlass.clearing)
    self.scale = Float(scale)
  }
}

extension Fjellglass.Mood {
  /// The appearance that resolves this mood's colour sets.
  nonisolated var traits: UITraitCollection {
    UITraitCollection(userInterfaceStyle: self == .polarnatt ? .dark : .light)
  }
}

/// The compiled Fjellglass pipelines, once per process. `nil` without a Metal device; the views then fall back
/// to the plain page colour.
final class FjellglassMetal {
  enum Failure: Error {
    case noDevice
    case noFunction(String)
  }

  static let shared: FjellglassMetal? = try? FjellglassMetal()

  /// The drawable format of the views and the format of the scene texture under the glass.
  static let drawableFormat = MTLPixelFormat.bgra8Unorm
  static let sceneFormat = MTLPixelFormat.rgba8Unorm

  let device: any MTLDevice
  let queue: any MTLCommandQueue
  private let sceneToDrawable: any MTLRenderPipelineState
  private let sceneToTexture: any MTLRenderPipelineState
  private let glass: any MTLRenderPipelineState

  init() throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
      throw Failure.noDevice
    }
    let library = try device.makeLibrary(source: FjellglassShaderSource.source, options: nil)
    func pipeline(_ fragment: String, _ format: MTLPixelFormat) throws -> any MTLRenderPipelineState {
      guard let vertex = library.makeFunction(name: "fullScreen") else {
        throw Failure.noFunction("fullScreen")
      }
      guard let function = library.makeFunction(name: fragment) else {
        throw Failure.noFunction(fragment)
      }
      let descriptor = MTLRenderPipelineDescriptor()
      descriptor.vertexFunction = vertex
      descriptor.fragmentFunction = function
      descriptor.colorAttachments[0].pixelFormat = format
      return try device.makeRenderPipelineState(descriptor: descriptor)
    }
    self.device = device
    self.queue = queue
    sceneToDrawable = try pipeline("tamokdalScene", Self.drawableFormat)
    sceneToTexture = try pipeline("tamokdalScene", Self.sceneFormat)
    glass = try pipeline("reededGlass", Self.drawableFormat)
  }

  /// A texture the scene can be rendered into and the glass can sample.
  func makeSceneTexture(width: Int, height: Int, format: MTLPixelFormat = sceneFormat) -> (any MTLTexture)? {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: format, width: max(width, 1), height: max(height, 1), mipmapped: false
    )
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .private
    return device.makeTexture(descriptor: descriptor)
  }

  /// Draws the scene into `target` (a drawable's or a scene texture's pass).
  func encodeScene(_ buffer: any MTLCommandBuffer, into pass: MTLRenderPassDescriptor, uniforms: SceneUniforms) {
    let format = pass.colorAttachments[0].texture?.pixelFormat
    run(buffer, pass, format == Self.sceneFormat ? sceneToTexture : sceneToDrawable) { encoder in
      var uniforms = uniforms
      encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SceneUniforms>.stride, index: 0)
    }
  }

  /// Draws reeded glass over `scene` into `pass`.
  func encodeGlass(
    _ buffer: any MTLCommandBuffer, into pass: MTLRenderPassDescriptor, scene: any MTLTexture, uniforms: GlassUniforms
  ) {
    run(buffer, pass, glass) { encoder in
      var uniforms = uniforms
      encoder.setFragmentBytes(&uniforms, length: MemoryLayout<GlassUniforms>.stride, index: 0)
      encoder.setFragmentTexture(scene, index: 0)
    }
  }

  static func pass(to texture: any MTLTexture) -> MTLRenderPassDescriptor {
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = texture
    pass.colorAttachments[0].loadAction = .dontCare
    pass.colorAttachments[0].storeAction = .store
    return pass
  }

  private func run(
    _ buffer: any MTLCommandBuffer,
    _ pass: MTLRenderPassDescriptor,
    _ pipeline: any MTLRenderPipelineState,
    bind: (any MTLRenderCommandEncoder) -> Void
  ) {
    guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
      return
    }
    encoder.setRenderPipelineState(pipeline)
    bind(encoder)
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    encoder.endEncoding()
  }
}
