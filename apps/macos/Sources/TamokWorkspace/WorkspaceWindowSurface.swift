import AppKit
import SwiftUI

/// The scene supplies the glass material. Its AppKit window must let that material composite and
/// keep it translucent while another app is active. A title-bar double-click stays AppKit's own.
struct WorkspaceWindowSurface: NSViewRepresentable {
  let reduceTransparency: Bool
  var backdrop: WorkspaceBackdrop = .tamokdalen
  var followsSystemAppearance = false

  func makeNSView(context _: Context) -> SurfaceView {
    SurfaceView()
  }

  func updateNSView(_ view: SurfaceView, context _: Context) {
    let changed = view.reduceTransparency != reduceTransparency
      || view.backdrop != backdrop
      || view.followsSystemAppearance != followsSystemAppearance
    view.reduceTransparency = reduceTransparency
    view.backdrop = backdrop
    view.followsSystemAppearance = followsSystemAppearance
    if changed || !view.hasAppliedAppearance {
      view.applyAppearance()
    }
  }

  final class SurfaceView: NSView {
    var reduceTransparency = false
    var backdrop: WorkspaceBackdrop = .tamokdalen
    var followsSystemAppearance = false
    private(set) var hasAppliedAppearance = false

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if let window {
        for name in [NSWindow.didResignKeyNotification, NSWindow.didBecomeKeyNotification] {
          NotificationCenter.default.removeObserver(self, name: name, object: window)
        }
      }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      for name in [NSWindow.didResignKeyNotification, NSWindow.didBecomeKeyNotification] {
        NotificationCenter.default.addObserver(self, selector: #selector(keyChanged), name: name, object: window)
      }
      applyAppearance()
    }

    @objc private func keyChanged() {
      applyAppearance()
    }

    func applyAppearance() {
      guard let window else { return }
      hasAppliedAppearance = true
      let background: NSColor = reduceTransparency ? WorkspaceChrome.solidNSWindowColor(for: backdrop) : .clear
      if window.backgroundColor != background {
        window.backgroundColor = background
      }
      if window.isOpaque != reduceTransparency {
        window.isOpaque = reduceTransparency
      }
      let targetAppearance: NSAppearance? = followsSystemAppearance
        ? nil
        : NSAppearance(named: backdrop == .light ? .aqua : .darkAqua)
      if window.appearance != targetAppearance {
        window.appearance = targetAppearance
      }
      if let app = NSApp, app.appearance != targetAppearance {
        app.appearance = targetAppearance
      }
      Self.keepMaterialsActive(in: window, active: !reduceTransparency)
    }

    /// AppKit draws a window's materials in their opaque inactive look when another app is frontmost.
    /// Keep them in the active state so the window stays translucent, as other Mac apps do.
    static func keepMaterialsActive(in window: NSWindow, active: Bool) {
      guard let root = window.contentView?.superview ?? window.contentView else { return }
      let state: NSVisualEffectView.State = active ? .active : .followsWindowActiveState
      var pending = [root]
      var visited = 0
      while let view = pending.popLast(), visited < 4096 {
        visited += 1
        if let effect = view as? NSVisualEffectView, effect.state != state {
          effect.state = state
        }
        pending.append(contentsOf: view.subviews)
      }
    }
  }
}

/// A double-click on empty title-bar space is AppKit's own. Its gesture recognizers read "Double-click a window's
/// title bar" (Zoom, Fill, Minimize or nothing) and leave toolbar items their clicks. A second handler in the
/// Workspace zoomed on the second mouse-down, and AppKit then zoomed back on the mouse-up (TAM-178). Each split's tab
/// bar is SwiftUI content below the title bar, so its empty space (`TitleBarSpace`) performs the same action here.
enum TitleBarDoubleClick {
  enum Action: Equatable {
    case zoom
    case minimize
    case none
  }

  /// `AppleActionOnDoubleClick` is "Maximize" (Zoom), "Fill", "Minimize" or "None". Older systems use the
  /// `AppleMiniaturizeOnDoubleClick` flag. The macOS default is Zoom. AppKit has no public Fill call,
  /// so Fill zooms.
  static func action(setting: String?, legacyMinimize: Bool) -> Action {
    switch setting {
    case "Minimize": .minimize
    case "None": .none
    case "Maximize", "Fill": .zoom
    default: legacyMinimize ? .minimize : .zoom
    }
  }

  /// System Settings writes these keys to the global domain, which the standard defaults search. A suite named
  /// after the global domain reads nothing.
  static func systemAction(_ defaults: UserDefaults = .standard) -> Action {
    action(
      setting: defaults.string(forKey: "AppleActionOnDoubleClick"),
      legacyMinimize: defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick")
    )
  }

  /// What a double-click on the tab bar's empty space does to its window.
  static func perform(in window: NSWindow?, action: Action = systemAction()) {
    guard let window else { return }
    switch action {
    case .zoom: window.zoom(nil)
    case .minimize: window.miniaturize(nil)
    case .none: break
    }
  }
}

/// Empty tab-bar space that answers a double-click as the title bar does. An AppKit view gets the event with its own
/// window, so the action never depends on which window is key.
struct TitleBarSpace: NSViewRepresentable {
  func makeNSView(context _: Context) -> SpaceView {
    SpaceView()
  }

  func updateNSView(_: SpaceView, context _: Context) {}

  final class SpaceView: NSView {
    /// A title bar answers a double-click in an inactive window too.
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
      true
    }

    override func mouseDown(with event: NSEvent) {
      if event.clickCount == 2 {
        TitleBarDoubleClick.perform(in: window)
      } else {
        super.mouseDown(with: event)
      }
    }
  }
}

/// Single-layer Liquid Glass chrome surfaces (`TAM-175`, `TAM-266`).
/// Native `NavigationSplitView` sidebars already carry macOS Liquid Glass, so sidebar chrome adds only a
/// lightweight cached static texture without stacking a second `.glassEffect`. Main and inspector panes sit
/// side by side so each carries at most one `.glassEffect` layer.
enum WorkspaceChrome {
  static let frameColor = Color(red: 0.10, green: 0.11, blue: 0.12)
  /// Reference tint values retained for contrast modelling.
  static let mainTint = 0.45
  static let sidebarTint = 0.62

  /// Neutral selection accent (white in dark, charcoal in light), never the system accent.
  static let selection = Color(nsColor: NSColor(name: nil) { appearance in
    let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    return NSColor(srgbRed: isDark ? 0.92 : 0.14, green: isDark ? 0.92 : 0.14, blue: isDark ? 0.92 : 0.14, alpha: 1)
  })

  static func solidNSWindowColor(for backdrop: WorkspaceBackdrop) -> NSColor {
    switch backdrop {
    case .tamokdalen: NSColor(srgbRed: 0.04, green: 0.07, blue: 0.11, alpha: 1)
    case .dark: .black
    case .light: NSColor(srgbRed: 0.95, green: 0.96, blue: 0.98, alpha: 1)
    }
  }

  static func solidWindowColor(for backdrop: WorkspaceBackdrop) -> Color {
    Color(nsColor: solidNSWindowColor(for: backdrop))
  }

  static func solidSidebarColor(for backdrop: WorkspaceBackdrop) -> Color {
    switch backdrop {
    case .tamokdalen: Color(red: 0.06, green: 0.10, blue: 0.15)
    case .dark: frameColor
    case .light: Color(red: 0.91, green: 0.93, blue: 0.96)
    }
  }

  static func main(reduceTransparency: Bool) -> some View {
    mainSurface(backdrop: .tamokdalen, style: .subtleStep, reduceTransparency: reduceTransparency)
  }

  static func sidebar(reduceTransparency: Bool) -> some View {
    sidebarSurface(backdrop: .tamokdalen, style: .subtleStep, reduceTransparency: reduceTransparency)
  }

  /// Single-layer Liquid Glass for the center terminal area.
  @ViewBuilder
  static func mainSurface(
    backdrop: WorkspaceBackdrop,
    style: WorkspaceGlassStyle,
    reduceTransparency: Bool
  ) -> some View {
    if reduceTransparency {
      solidWindowColor(for: backdrop)
    } else {
      let texture = WorkspaceGlassTextureCache.shared.image(for: backdrop, style: style, region: .main)
      ZStack {
        Color.clear.glassEffect(.regular, in: Rectangle())
        Image(nsImage: texture).resizable().interpolation(.high).allowsHitTesting(false)
      }
    }
  }

  /// Lightweight static tint over `NavigationSplitView`'s native Liquid Glass sidebar (never double-stacked).
  @ViewBuilder
  static func sidebarSurface(
    backdrop: WorkspaceBackdrop,
    style: WorkspaceGlassStyle,
    reduceTransparency: Bool
  ) -> some View {
    if reduceTransparency {
      solidSidebarColor(for: backdrop)
    } else {
      let texture = WorkspaceGlassTextureCache.shared.image(for: backdrop, style: style, region: .sidebar)
      Image(nsImage: texture).resizable().interpolation(.high).allowsHitTesting(false)
    }
  }
}

/// Withdraw the workspace's command target on close, including while its view is still retained,
/// and track AppKit/SwiftUI sheet presentation on the hosting window.
struct ReaderWindowPrivacy: NSViewRepresentable {
  let workspace: Workspace
  var modalSheets: WorkspaceModalSheetState?

  func makeNSView(context _: Context) -> PrivacyView {
    let view = PrivacyView()
    view.workspace = workspace
    view.modalSheets = modalSheets
    return view
  }

  func updateNSView(_ view: PrivacyView, context _: Context) {
    view.workspace = workspace
    view.modalSheets = modalSheets
  }

  final class PrivacyView: NSView {
    weak var workspace: Workspace?
    weak var modalSheets: WorkspaceModalSheetState?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if let window {
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.willCloseNotification, object: window)
        center.removeObserver(self, name: NSWindow.willBeginSheetNotification, object: window)
        center.removeObserver(self, name: NSWindow.didEndSheetNotification, object: window)
        modalSheets?.syncWindowSheetCount(0)
      }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      window.disableSnapshotRestoration()
      modalSheets?.syncWindowSheetCount(window.sheets.count)
      let center = NotificationCenter.default
      center.addObserver(
        self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: window
      )
      center.addObserver(
        self, selector: #selector(windowWillBeginSheet), name: NSWindow.willBeginSheetNotification, object: window
      )
      center.addObserver(
        self, selector: #selector(windowDidEndSheet), name: NSWindow.didEndSheetNotification, object: window
      )
    }

    @objc private func windowWillClose(_: Notification) {
      workspace?.hideReaders()
    }

    @objc private func windowWillBeginSheet(_: Notification) {
      modalSheets?.beginWindowSheet()
    }

    @objc private func windowDidEndSheet(_: Notification) {
      modalSheets?.endWindowSheet()
    }
  }
}
