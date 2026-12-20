import SwiftUI
import TamokProtocol

/// Working, waiting, idle, done or failed, before a tab's title. Decorative: the row's state reaches
/// VoiceOver through the session itself.
struct TabStatusMark: View {
  let state: SessionState?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.controlActiveState) private var controlActiveState
  @Environment(\.scenePhase) private var scenePhase

  /// The same sRGB values as the iPhone StatusDone colour set.
  static let aurora = Color(nsColor: NSColor(name: "StatusDone") { appearance in
    if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
      NSColor(srgbRed: 0x59 / 255, green: 0xE3 / 255, blue: 0xA7 / 255, alpha: 1)
    } else {
      NSColor(srgbRed: 0x1B / 255, green: 0x77 / 255, blue: 0x52 / 255, alpha: 1)
    }
  })

  /// Warm amber that maintains WCAG AA contrast on both Light and Dark/Tamokdalen backdrops.
  static let warmAmber = Color(nsColor: NSColor(name: "StatusNeedsYou") { appearance in
    if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
      NSColor(srgbRed: 0.98, green: 0.78, blue: 0.24, alpha: 1)
    } else {
      NSColor(srgbRed: 0.62, green: 0.40, blue: 0.02, alpha: 1)
    }
  })

  var body: some View {
    if let (symbol, color) = Self.symbol(for: state) {
      let pulseActive = WorkingPulsePolicy.shouldAnimate(
        isWorking: state == .working,
        reduceMotion: reduceMotion,
        controlActiveState: controlActiveState,
        scenePhase: scenePhase
      )
      Image(systemName: symbol)
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(color)
        .frame(width: 12)
        .symbolEffect(.pulse, isActive: pulseActive)
    }
  }

  static func label(for state: SessionState) -> String {
    switch state {
    case .working: "Working"
    case .needsYou: "Needs you"
    case .failed: "Failed"
    case .idle: "Idle"
    case .done: "Done"
    case .unknown: "Unknown"
    }
  }

  static func symbol(for state: SessionState?) -> (String, Color)? {
    switch state {
    case .working: ("asterisk", aurora)
    case .needsYou: ("exclamationmark.circle.fill", warmAmber)
    case .failed: ("xmark.circle.fill", .red)
    case .done: ("checkmark.circle", aurora)
    case .idle: ("moon.zzz", .secondary)
    case .unknown, nil: nil
    }
  }
}

/// The selected tab: lighter glass with a thin line on top, white in the focused split and grey in the others.
/// Reduce Transparency uses a solid fill.
struct TabHighlight: View {
  let selected: Bool
  var focusedSplit = true
  let reduceTransparency: Bool
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    if selected {
      ZStack(alignment: .top) {
        if reduceTransparency {
          RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(colorScheme == .light ? Color(white: 0.84) : Color(white: 0.24))
        } else {
          Color.clear.glassEffect(
            .regular.tint(colorScheme == .light ? .black.opacity(0.08) : .white.opacity(0.10)),
            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
          )
        }
        Capsule().fill(focusedSplit ? WorkspaceChrome.selection : Color.secondary.opacity(0.6))
          .frame(height: 2).padding(.horizontal, 6)
      }
    }
  }
}

/// A tab's close button appears while the pointer is over that tab, or on the selected tab while
/// the pointer is over its tab bar.
enum TabCloseVisibility {
  static func isVisible(tab: UUID, selected: Bool, hoveredTab: UUID?, hoveringBar: Bool) -> Bool {
    hoveredTab == tab || (selected && hoveringBar)
  }
}

/// Split and window actions, shared by each split's chevron menu and the Readers menu. A split's
/// menu acts on that split's selected tab.
struct SplitMenuItems: View {
  let workspace: Workspace?
  /// Nil acts on the focused split. A split's own menu leaves the shortcuts to the Readers menu,
  /// so two tab bars never answer the same key.
  var split: UUID?
  /// The Readers menu already has Split Reader (⌘D) for the same action.
  var includesSplitRight = true
  /// Set when a detached terminal window is key so ⇧⌘M docks it back into the main Workspace.
  var detachedActions: DetachedWindowActions?

  private var layout: WorkspaceLayout? {
    workspace?.layout
  }

  private var canSplit: Bool {
    workspace?.canSplit == true
  }

  private var isSplit: Bool {
    layout?.isSplit == true
  }

  private func shortcut(_ key: KeyEquivalent, _ modifiers: EventModifiers = .command) -> KeyboardShortcut? {
    split == nil ? KeyboardShortcut(key, modifiers: modifiers) : nil
  }

  private func split(_ edge: WorkspaceLayout.SplitEdge) {
    workspace?.layout.focusSplit(split)
    workspace?.split(edge)
  }

  private func perform(_ change: (inout WorkspaceLayout) -> Void) {
    guard let workspace else { return }
    var next = workspace.layout
    next.focusSplit(split)
    change(&next)
    workspace.layout = next
  }

  var body: some View {
    if includesSplitRight {
      Button("Split Right") { split(.right) }
        .keyboardShortcut(shortcut("d"))
        .disabled(!canSplit)
    }
    Button("Split Left") { split(.left) }
      .disabled(!canSplit)
    Button("Split Down") { split(.down) }
      .keyboardShortcut(shortcut("d", [.command, .shift]))
      .disabled(!canSplit)
    Button("Split Up") { split(.up) }
      .disabled(!canSplit)
    Divider()
    Button("Equalize Splits") { perform { $0.equalizeSplits() } }
      .disabled(!isSplit)
    Divider()
    Button(layout?.isZoomed == true ? "Restore Split" : "Toggle Split Zoom") {
      perform { $0.toggleSplitZoom() }
    }
    .keyboardShortcut(shortcut(.return, [.command, .shift]))
    .disabled(!isSplit)
    if let detachedActions {
      Button("Return to Workspace") { detachedActions.returnToWorkspace() }
        .keyboardShortcut(shortcut("m", [.command, .shift]))
    } else {
      Button("Move to New Window") { workspace?.moveTabToNewWindow(inSplit: split) }
        .keyboardShortcut(shortcut("m", [.command, .shift]))
        .disabled(workspace?.canDetach(inSplit: split) != true)
    }
  }

  /// Native AppKit menu entries mirroring `SplitMenuItems` for each split tab bar's chevron button.
  static func anchoredEntries(workspace: Workspace, split: UUID) -> [AnchoredMenuEntry] {
    let canSplit = workspace.canSplit
    let isSplit = workspace.layout.isSplit
    let splitAction: (WorkspaceLayout.SplitEdge) -> () -> Void = { edge in
      {
        workspace.layout.focusSplit(split)
        workspace.split(edge)
      }
    }
    func mutateLayout(_ change: @escaping (inout WorkspaceLayout) -> Void) -> () -> Void {
      {
        var next = workspace.layout
        next.focusSplit(split)
        change(&next)
        workspace.layout = next
      }
    }
    return [
      .action(title: "Split Right", enabled: canSplit, perform: splitAction(.right)),
      .action(title: "Split Left", enabled: canSplit, perform: splitAction(.left)),
      .action(title: "Split Down", enabled: canSplit, perform: splitAction(.down)),
      .action(title: "Split Up", enabled: canSplit, perform: splitAction(.up)),
      .separator,
      .action(title: "Equalize Splits", enabled: isSplit, perform: mutateLayout { $0.equalizeSplits() }),
      .separator,
      .action(
        title: workspace.layout.isZoomed ? "Restore Split" : "Toggle Split Zoom",
        enabled: isSplit,
        perform: mutateLayout { $0.toggleSplitZoom() }
      ),
      .action(title: "Move to New Window", enabled: workspace.canDetach(inSplit: split)) {
        workspace.moveTabToNewWindow(inSplit: split)
      },
    ]
  }
}

/// Tabs keep their natural width while they fit. Otherwise the widest tabs shrink first, down to a
/// minimum width, and the strip scrolls only past that. Caches subview measurements across `sizeThatFits`
/// and `placeSubviews` so switching or hovering a tab never double-measures the strip.
struct TabStripLayout: Layout {
  /// The scroll view's width. A strip inside a scroll view is never offered it.
  let available: CGFloat?
  static let spacing: CGFloat = 2
  /// Leaves room for ~12-15 title characters beside the status badge, agent mark, and trailing close/⌘N slot (~81 pt).
  static let minimumWidth: CGFloat = 168

  static func widths(natural: [CGFloat], available: CGFloat) -> [CGFloat] {
    let room = available - spacing * CGFloat(max(0, natural.count - 1))
    guard natural.reduce(0, +) > room else { return natural }
    let sorted = natural.sorted()
    var remaining = room
    var cap = minimumWidth
    for (index, width) in sorted.enumerated() {
      let share = remaining / CGFloat(sorted.count - index)
      if width >= share {
        cap = max(minimumWidth, share)
        break
      }
      remaining -= width
    }
    return natural.map { min($0, cap) }
  }

  struct Cache {
    var widths: [CGFloat] = []
    var height: CGFloat = 0
  }

  func makeCache(subviews: Subviews) -> Cache {
    measure(subviews)
  }

  func updateCache(_ cache: inout Cache, subviews: Subviews) {
    cache = measure(subviews)
  }

  private func measure(_ subviews: Subviews) -> Cache {
    let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
    let natural = sizes.map(\.width)
    let resolved = available.map { Self.widths(natural: natural, available: $0) } ?? natural
    return Cache(widths: resolved, height: sizes.map(\.height).max() ?? 0)
  }

  func sizeThatFits(proposal _: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
    if cache.widths.count != subviews.count {
      cache = measure(subviews)
    }
    let total = cache.widths.reduce(0, +) + Self.spacing * CGFloat(max(0, cache.widths.count - 1))
    return CGSize(width: total, height: cache.height)
  }

  func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
    if cache.widths.count != subviews.count {
      cache = measure(subviews)
    }
    var x = bounds.minX
    for (subview, width) in zip(subviews, cache.widths) {
      subview.place(
        at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
        proposal: ProposedViewSize(width: width, height: bounds.height)
      )
      x += width + Self.spacing
    }
  }
}

/// A small close mark. Hidden marks keep their place and stay available to VoiceOver.
struct TabCloseButtonStyle: ButtonStyle {
  let visible: Bool

  func makeBody(configuration: Configuration) -> some View {
    TabCloseMark(label: configuration.label, pressed: configuration.isPressed, visible: visible)
  }
}

private struct TabCloseMark<Label: View>: View {
  let label: Label
  let pressed: Bool
  let visible: Bool
  @State private var hovering = false

  var body: some View {
    label
      .labelStyle(.iconOnly)
      .font(.system(size: 9, weight: .bold))
      .foregroundStyle(.secondary)
      .frame(width: 16, height: 16)
      .background {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
          .fill(Color.primary.opacity(pressed ? 0.22 : hovering ? 0.12 : 0))
      }
      .contentShape(Rectangle())
      .opacity(visible ? 1 : 0)
      .onHover { hovering = $0 }
  }
}
