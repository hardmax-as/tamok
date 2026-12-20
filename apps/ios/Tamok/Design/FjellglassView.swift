import MetalKit
import SwiftUI

/// What a `FjellglassView` draws and with what, set by SwiftUI on every update.
struct FjellglassParameters: Equatable {
  enum Kind: Equatable {
    /// The scene alone, washed with the page colour (the inbox backdrop).
    case backdrop
    /// Reeded glass over the scene (the Today card).
    case glass
  }

  var kind: Kind
  var mood: Fjellglass.Mood
  /// The size of the scene; `nil` is the view's own size (the glass is a window onto its own valley).
  var sceneSize: CGSize?
  var lens = GlassLens()
  var reduceMotion = false
  var paused = false

  /// Whether the Metal view stops its continuous render loop (Reduce Motion, inactive app, or obscured screen).
  var isStill: Bool {
    reduceMotion || paused
  }
}

/// A small MTKView that renders Tamokdalen (`FjellglassMetal`). It runs its own render loop at
/// `framesPerSecond`; with Reduce Motion it draws once per change and the scene stands still.
struct FjellglassView: UIViewRepresentable {
  let parameters: FjellglassParameters
  var framesPerSecond = 30
  /// Drawable pixels per point; the backdrop draws at 2× to save work, the glass at the screen's scale.
  var contentScale: CGFloat?

  func makeCoordinator() -> FjellglassRenderer {
    FjellglassRenderer(parameters: parameters)
  }

  func makeUIView(context: Context) -> MTKView {
    let view = MTKView(frame: .zero, device: FjellglassMetal.shared?.device)
    view.delegate = context.coordinator
    view.colorPixelFormat = FjellglassMetal.drawableFormat
    view.framebufferOnly = true
    view.isOpaque = true
    view.isUserInteractionEnabled = false
    view.isAccessibilityElement = false
    view.backgroundColor = Palette.Token.page.uiColor
    if let contentScale {
      view.contentScaleFactor = contentScale
    }
    context.coordinator.attach(view)
    return view
  }

  func updateUIView(_ view: MTKView, context: Context) {
    let previous = context.coordinator.parameters
    context.coordinator.parameters = parameters
    view.preferredFramesPerSecond = framesPerSecond
    let visualChange = previous.kind != parameters.kind
      || previous.mood != parameters.mood
      || previous.sceneSize != parameters.sceneSize
      || previous.lens != parameters.lens
      || previous.reduceMotion != parameters.reduceMotion
    context.coordinator.attach(view)
    context.coordinator.applyPlaybackState(redrawIfStill: visualChange)
  }

  static func dismantleUIView(_ view: MTKView, coordinator: FjellglassRenderer) {
    view.isPaused = true
    coordinator.detach()
  }
}

/// Draws one frame of a `FjellglassView`: the scene straight into the drawable (backdrop), or the scene into a
/// texture of one texel per point and the reeded glass over it (glass), as the reference's two passes.
final class FjellglassRenderer: NSObject, MTKViewDelegate {
  var parameters: FjellglassParameters
  private weak var view: MTKView?
  private var appResigned = false
  private var hasDrawnFrame = false
  private let start = Date()
  private var sceneTexture: (any MTLTexture)?

  init(parameters: FjellglassParameters) {
    self.parameters = parameters
    super.init()
    let center = NotificationCenter.default
    center.addObserver(
      self, selector: #selector(handleWillResignActive),
      name: UIApplication.willResignActiveNotification, object: nil
    )
    center.addObserver(
      self, selector: #selector(handleDidBecomeActive),
      name: UIApplication.didBecomeActiveNotification, object: nil
    )
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  func attach(_ view: MTKView) {
    self.view = view
  }

  func detach() {
    view?.isPaused = true
    view = nil
  }

  func applyPlaybackState(redrawIfStill: Bool) {
    guard let view else { return }
    let still = parameters.isStill || appResigned
    view.enableSetNeedsDisplay = still
    view.isPaused = still
    if still, !appResigned, redrawIfStill || !hasDrawnFrame {
      view.setNeedsDisplay()
    }
  }

  @objc private func handleWillResignActive() {
    appResigned = true
    applyPlaybackState(redrawIfStill: false)
  }

  @objc private func handleDidBecomeActive() {
    appResigned = false
    applyPlaybackState(redrawIfStill: parameters.isStill)
  }

  func mtkView(_: MTKView, drawableSizeWillChange _: CGSize) {
    sceneTexture = nil
  }

  func draw(in view: MTKView) {
    guard !appResigned,
          let metal = FjellglassMetal.shared,
          let pass = view.currentRenderPassDescriptor,
          let drawable = view.currentDrawable,
          let buffer = metal.queue.makeCommandBuffer()
    else {
      return
    }
    hasDrawnFrame = true
    let size = view.bounds.size
    let scale = view.drawableSize.width / max(size.width, 1)
    let now = Date()
    let time = Fjellglass.sceneTime(elapsed: now.timeIntervalSince(start), reduceMotion: parameters.reduceMotion)
    let mood = parameters.mood
    switch parameters.kind {
    case .backdrop:
      let scene = SceneUniforms(
        mood: mood, origin: .zero, sceneSize: parameters.sceneSize ?? size, scale: scale, time: time,
        wash: Fjellglass.backdropWash, lift: Fjellglass.sceneLift
      )
      metal.encodeScene(buffer, into: pass, uniforms: scene)
    case .glass:
      let width = Int(size.width.rounded(.up))
      let height = Int(size.height.rounded(.up))
      if sceneTexture?.width != width || sceneTexture?.height != height {
        sceneTexture = metal.makeSceneTexture(width: width, height: height)
      }
      guard let texture = sceneTexture else {
        return
      }
      let scene = SceneUniforms(
        mood: mood, origin: .zero, sceneSize: parameters.sceneSize ?? size, scale: 1, time: time, wash: 0,
        lift: Fjellglass.glassLift
      )
      metal.encodeScene(buffer, into: FjellglassMetal.pass(to: texture), uniforms: scene)
      let lensOn = parameters.reduceMotion ? 0 : parameters.lens.strength(at: now)
      let glass = GlassUniforms(
        mood: mood, viewSize: size, lens: parameters.lens.center, lensOn: lensOn, scale: scale, time: time
      )
      metal.encodeGlass(buffer, into: pass, scene: texture, uniforms: glass)
    }
    buffer.present(drawable)
    buffer.commit()
  }
}
