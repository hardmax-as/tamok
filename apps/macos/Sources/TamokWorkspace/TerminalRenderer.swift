import AppKit
import QuartzCore
import SwiftTerm

/// How Workspace's local terminals draw (TAM-171).
///
/// - SwiftTerm's view display link on macOS 14 and later makes AppKit hold key events until the next frame:
///   a median 5 ms from key to terminal at 120 Hz in the TAM-158 benchmark. A `CVDisplayLink` does not.
///   SwiftTerm reads `SWIFTTERM_FORCE_CVDISPLAYLINK` each time a terminal view attaches to a window, so
///   ``applyDisplayLink()`` runs before the first terminal exists. A value already in the launch environment
///   wins, which keeps the old path reachable for comparison.
/// - SwiftTerm's Metal renderer draws a terminal while that terminal is in a window. A hidden tab's terminal
///   keeps its Metal surface and glyph atlas only while it is the most recently shown hidden terminal
///   (``TerminalWarmth``), so switching back to the previous tab skips rebuilding them. Every other hidden
///   terminal gives them back, about 13 MiB each. `TAMOK_TERMINAL_RENDERER=coregraphics` keeps Core Graphics
///   everywhere.
nonisolated enum TerminalRenderer {
  static let displayLinkVariable = "SWIFTTERM_FORCE_CVDISPLAYLINK"

  static func applyDisplayLink() {
    setenv(displayLinkVariable, "1", 0)
  }

  static func prefersMetal(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
    environment["TAMOK_TERMINAL_RENDERER"] != "coregraphics"
  }
}

/// The hidden terminals that keep Metal: the `capacity` most recently shown terminals that are not in a
/// window. SwiftTerm keeps a Metal terminal's surface, renderer and glyph atlas while the view is out of
/// its window and reuses them when the view returns to the same window. Turning Metal off on hide made
/// every tab switch rebuild them (TAM-171, 5 December: switch p50 4.8 ms slower than Core Graphics).
@MainActor
final class TerminalWarmth {
  /// Six warm tabs cover switching freely across an active folder's tabs without synchronous Metal pipeline
  /// teardown/rebuilds, while ``HiddenDrawables`` shrinks each hidden tab's GPU surface to 1×1 px after two seconds.
  static let shared = TerminalWarmth(capacity: 6)

  let capacity: Int
  /// Most recently shown first.
  private var recent: [Weak] = []

  private struct Weak {
    weak var terminal: LocalTerminal?
  }

  init(capacity: Int) {
    self.capacity = capacity
  }

  /// A terminal entered a window: it becomes the most recently shown one.
  func shown(_ terminal: LocalTerminal) {
    recent.removeAll { $0.terminal == nil || $0.terminal === terminal }
    recent.insert(Weak(terminal: terminal), at: 0)
    refresh()
  }

  /// A terminal left its window: it stays warm only if it is among the most recent hidden ones.
  func hidden(_: LocalTerminal) {
    refresh()
  }

  /// A closed terminal never stays warm.
  func forget(_ terminal: LocalTerminal) {
    recent.removeAll { $0.terminal == nil || $0.terminal === terminal }
    terminal.updateRenderer()
  }

  func isWarm(_ terminal: LocalTerminal) -> Bool {
    warm.contains { $0 === terminal }
  }

  private var warm: [LocalTerminal] {
    Array(recent.lazy.compactMap(\.terminal).filter { $0.window == nil }.prefix(capacity))
  }

  /// Applies the new warm set: a hidden terminal that fell out of it gives Metal back.
  private func refresh() {
    recent.removeAll { $0.terminal == nil }
    for terminal in recent.compactMap(\.terminal) {
      terminal.updateRenderer()
    }
  }
}

/// The drawables of a warm hidden terminal. SwiftTerm keeps a hidden Metal terminal's layer with its drawables, two
/// full-size surfaces of about 6.7 MiB each in a 1080 × 620 window, although nothing shows them. Shrinking the layer's
/// drawable to one pixel lets Core Animation free one or both of them within a minute (TAM-158, 7 December: 2 tabs at
/// 73–82 MiB instead of 88–90) while the renderer and glyph atlas stay, which is what makes switching back fast. The
/// size comes back before the terminal re-enters its window, and SwiftTerm draws a full frame when it does. Assigning
/// `drawableSize` the same value, or clearing the layer's contents, freed nothing.
struct HiddenDrawables {
  /// The drawable size to restore, while the drawables are given back.
  private(set) var saved: CGSize?

  /// SwiftTerm's Metal surface: the one subview its terminal view backs with a `CAMetalLayer`.
  static func layer(of terminal: TerminalView) -> CAMetalLayer? {
    terminal.subviews.lazy.compactMap { $0.layer as? CAMetalLayer }.first
  }

  static func needsRelease(_ terminal: TerminalView) -> Bool {
    guard let layer = Self.layer(of: terminal) else { return false }
    return layer.drawableSize.width > 1 || layer.drawableSize.height > 1
  }

  /// For a hidden terminal that keeps Metal. Shrinks the layer even if a delayed layout restored full dimensions.
  mutating func release(_ terminal: TerminalView) {
    guard let layer = Self.layer(of: terminal),
          layer.drawableSize.width > 1 || layer.drawableSize.height > 1 else { return }
    if saved == nil {
      saved = layer.drawableSize
    }
    layer.drawableSize = CGSize(width: 1, height: 1)
  }

  /// Computes the expected backing pixel size of `layer` from its current bounds and scale.
  static func backingSize(of layer: CAMetalLayer, scale: CGFloat?) -> CGSize? {
    let bounds = layer.bounds.size
    guard bounds.width > 0, bounds.height > 0 else { return nil }
    let effectiveScale = max(1, scale ?? layer.contentsScale)
    return CGSize(width: (bounds.width * effectiveScale).rounded(), height: (bounds.height * effectiveScale).rounded())
  }

  /// Syncs a visible Metal layer's `contentsScale` and `drawableSize` to its current bounds so a window resize while
  /// hidden or live never stretches a stale drawable across a different aspect ratio.
  static func syncDrawableSize(of terminal: TerminalView, scale: CGFloat?) {
    guard let layer = Self.layer(of: terminal) else { return }
    if let scale, scale > 0, layer.contentsScale != scale {
      layer.contentsScale = scale
    }
    guard let target = backingSize(of: layer, scale: scale), layer.drawableSize != target else { return }
    layer.drawableSize = target
  }

  /// Before the terminal re-enters a window: restores the layer's drawable size to its current backing bounds (falling
  /// back to the saved size only if bounds are not laid out yet), never re-applying a stale pre-resize size.
  mutating func restore(_ terminal: TerminalView, scale: CGFloat? = nil) {
    guard let fallback = saved else { return }
    saved = nil
    guard let layer = Self.layer(of: terminal) else { return }
    if let scale, scale > 0, layer.contentsScale != scale {
      layer.contentsScale = scale
    }
    layer.drawableSize = Self.backingSize(of: layer, scale: scale) ?? fallback
  }

  /// Metal was turned off or on: the next surface is a new one with its own size.
  mutating func forget() {
    saved = nil
  }
}

extension LocalTerminal {
  /// A hidden tab's terminal keeps its Metal surface and glyph atlas while it is warm and gives them back
  /// otherwise. Without a Metal device the terminal stays on Core Graphics.
  func updateRenderer() {
    let wanted = prefersMetal && (window != nil || warmth.isWarm(self))
    guard wanted != renderer.isUsingMetalRenderer else { return }
    cancelDrawableRelease()
    hiddenDrawables.forget()
    try? renderer.setUseMetal(wanted)
    if window == nil, renderer.isUsingMetalRenderer {
      scheduleDrawableRelease()
    }
  }

  /// Reclaims hidden Metal drawables after `drawableReleaseDelay`, keeping rapid tab switches zero-allocation.
  func scheduleDrawableRelease() {
    cancelDrawableRelease()
    guard !isClosed, window == nil, renderer.isUsingMetalRenderer else { return }
    if drawableReleaseDelay <= .zero {
      hiddenDrawables.release(renderer)
      return
    }
    let delay = drawableReleaseDelay
    drawableReleaseTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: delay)
      guard let self, !Task.isCancelled, !isClosed, window == nil, renderer.isUsingMetalRenderer else { return }
      hiddenDrawables.release(renderer)
      drawableReleaseTask = nil
    }
  }

  func rearmDrawableReleaseIfHidden() {
    guard !isClosed, window == nil, renderer.isUsingMetalRenderer, drawableReleaseTask == nil,
          HiddenDrawables.needsRelease(renderer) else { return }
    scheduleDrawableRelease()
  }

  func cancelDrawableRelease() {
    drawableReleaseTask?.cancel()
    drawableReleaseTask = nil
  }

  func sendWindowSize(columns: Int? = nil, rows: Int? = nil, force: Bool = false) {
    let dims = renderer.terminalDimensions
    let cols = columns ?? dims.cols
    let rowCount = rows ?? dims.rows
    guard cols > 0, rowCount > 0 else { return }
    if !force, let last = lastSentDimensions, last.cols == cols, last.rows == rowCount {
      return
    }
    lastSentDimensions = (cols, rowCount)
    if let rostaTransport {
      rostaTransport.resize(columns: cols, rows: rowCount)
    } else if let process, process.running {
      var size = winsize(
        ws_row: UInt16(clamping: rowCount),
        ws_col: UInt16(clamping: cols),
        ws_xpixel: 0,
        ws_ypixel: 0
      )
      _ = process.updateWindowSize(&size)
    }
  }
}
