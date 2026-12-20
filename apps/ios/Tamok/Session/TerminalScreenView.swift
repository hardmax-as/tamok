#if canImport(SwiftTerm)
  import SwiftTerm
#endif
import SwiftUI
import TamokClient
import TamokProtocol
import UIKit

#if canImport(SwiftTerm)

  /// A read-only SwiftTerm view of the host's screen snapshot.
  ///
  /// - It renders at the host's columns and rows: the emulator is resized to the snapshot's size and
  ///   the view gets exactly that frame inside a scroll view, so the phone never asks the host to
  ///   resize the PTY (docs/STACK.md, Terminal view).
  /// - Pinch scales the grid; pan scrolls when the screen is wider than the phone.
  /// - The VT text passes through `VTSanitizer` first (no OSC 8 links, OSC 52 clipboard, titles,
  ///   DCS/APC, or resize sequences), and the terminal view takes no input: no keyboard, no
  ///   selection, no link taps, and anything it would send back is dropped.
  struct TerminalScreenView: UIViewRepresentable {
    let snapshot: ScreenSnapshot
    var history: TerminalHistory?
    var shared: SessionReadingPosition?
    var transfer: SessionReadingPosition.Transfer?
    var readingSelection: ScreenSnapshot?
    var requestHistory: () -> Void = {}
    var requestOlderPage: () -> Void = {}
    var canLoadOlder = false
    var requestNewer: () -> Void = {}
    var userScrolled: (CGFloat, CGFloat) -> Void = { _, _ in }
    /// How far the floating session header covers the view's top (TAM-170): the grid scrolls under it.
    var topInset: CGFloat = 0

    var liveVisible = true
    #if DEBUG
      @Environment(\.terminalTimingInput) private var timingInput
      @AppStorage(TerminalUpdateExperiment.setting) private var useUpdateLink = false
      @AppStorage(TerminalFrameTrace.setting) private var recordFrames = false
    #endif

    func makeUIView(context _: Context) -> TerminalScreenContainer {
      TerminalScreenContainer()
    }

    #if DEBUG
      static func dismantleUIView(_ view: TerminalScreenContainer, coordinator _: ()) {
        view.experiment?.stop()
      }
    #endif

    func updateUIView(_ view: TerminalScreenContainer, context: Context) {
      view.userScrolled = userScrolled
      view.requestHistory = requestHistory
      view.requestOlderPage = requestOlderPage
      view.canLoadOlder = canLoadOlder
      view.requestNewer = requestNewer
      view.applySoftScrollEdges(reduceTransparency: context.environment.accessibilityReduceTransparency)
      view.setTopInset(topInset)
      view.shared = shared
      #if DEBUG
        view.configureExperiment(
          enabled: useUpdateLink, recording: recordFrames,
          visible: liveVisible && context.environment.scenePhase == .active, input: timingInput
        )
      #endif
      view.show(snapshot, history: history)
      view.restore(transfer)
      view.recordSelection(readingSelection, history: history)
    }
  }

  final class TerminalScreenContainer: UIScrollView, UIScrollViewDelegate {
    // SwiftTerm draws using its frame as well as its bounds. Zoom the enclosing canvas so the
    // terminal itself always has an untransformed frame in host-grid coordinates.
    var userScrolled: (CGFloat, CGFloat) -> Void = { _, _ in }
    var requestHistory: () -> Void = {}
    var requestOlderPage: () -> Void = {}
    var canLoadOlder = false
    var requestNewer: () -> Void = {}
    var previousScrollOffset: CGFloat = 0
    var dragStartOffset: CGFloat = 0
    var distanceToBottom: CGFloat = 0
    var requestedDuringDrag = false
    var liveOffset = CGPoint.zero
    var historyView: TerminalHistoryRows?
    weak var shared: SessionReadingPosition?
    var recordedSelection: ScreenSnapshot?
    var recordedPage: TerminalHistory?
    var restoredID: UUID?
    var pendingTransfer: SessionReadingPosition.Transfer?
    var shownHistory: TerminalHistory?
    let canvas = UIView()
    let terminal: TerminalView
    #if DEBUG
      var experiment: TerminalUpdateExperiment?
    #endif
    private var shownVT: String?
    private var fittedScale: CGFloat = 1
    private var fittedWidth: CGFloat = 0
    /// Both canvases include this padding so SwiftTerm keeps the last cell and their fitted scales match.
    let gridPadding: CGFloat = 0.5

    init() {
      terminal = TerminalView(
        frame: .zero,
        font: UIFont.monospacedSystemFont(ofSize: 12, weight: .regular),
        options: TerminalOptions(convertEol: true, scrollback: 0)
      )
      super.init(frame: .zero)
      backgroundColor = .black
      indicatorStyle = .white
      alwaysBounceVertical = true
      panGestureRecognizer.addTarget(self, action: #selector(readOnDrag))
      bouncesZoom = false
      terminal.terminalDelegate = self
      terminal.isUserInteractionEnabled = false
      terminal.linkReporting = .none
      terminal.allowMouseReporting = false
      terminal.nativeBackgroundColor = .black
      terminal.nativeForegroundColor = UIColor(white: 0.9, alpha: 1)
      terminal.isAccessibilityElement = false
      delegate = self
      maximumZoomScale = 2
      contentInsetAdjustmentBehavior = .never
      canvas.addSubview(terminal)
      addSubview(canvas)
      accessibilityIdentifier = "terminal-screen"
      isAccessibilityElement = true
      accessibilityLabel = "Terminal screen"
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
      nil
    }

    /// The top of the grid with the header inset; offsets below it are under the floating header.
    var topOffset: CGFloat {
      -adjustedContentInset.top
    }

    /// The offset that shows the grid's last row at the bottom of the view.
    var bottomOffset: CGFloat {
      max(topOffset, contentSize.height + adjustedContentInset.bottom - bounds.height)
    }

    /// Lets the grid scroll under the floating session header (TAM-170). A view resting at the top stays there.
    func setTopInset(_ inset: CGFloat) {
      guard contentInset.top != inset else { return }
      let resting = contentOffset.y <= topOffset + 0.5
      contentInset.top = inset
      verticalScrollIndicatorInsets.top = inset
      if resting {
        contentOffset.y = topOffset
      }
    }

    override var accessibilityValue: String? {
      get {
        guard historyView == nil, let grid = terminal.terminalContentSnapshot(region: .viewport) else {
          return super.accessibilityValue
        }
        let text = grid.rows.map(\.text).joined(separator: "\n")
        return [super.accessibilityValue ?? "", String(text.prefix(WireLimits.maxTextCharacters))]
          .joined(separator: "\n")
      }
      set { super.accessibilityValue = newValue }
    }

    func show(_ snapshot: ScreenSnapshot, history: TerminalHistory? = nil) {
      #if DEBUG
        if history == nil, historyView == nil, let experiment, experiment.canSchedule {
          let size = TerminalLayout.clampedSize(snapshot)
          let grid = terminal.terminalInputStateSnapshot()?.dimensions
          if shownVT == snapshot.vt, grid?.cols == size.columns, grid?.rows == size.rows {
            experiment.pending = nil
          } else {
            experiment.schedule(snapshot)
          }
          return
        }
        experiment?.pending = nil
      #endif
      apply(snapshot, history: history)
    }

    func apply(_ snapshot: ScreenSnapshot, history: TerminalHistory? = nil) {
      if let history {
        if shownVT == nil {
          apply(snapshot)
        }
        if shownHistory != history {
          showHistory(history, snapshot: snapshot)
        }
        return
      }
      let returning = historyView != nil
      if returning {
        historyView?.removeFromSuperview()
        historyView = nil
        shownHistory = nil
        terminal.isHidden = false
        shownVT = nil
      }
      let (columns, rows) = TerminalLayout.clampedSize(snapshot)
      let current = terminal.terminalInputStateSnapshot()?.dimensions
      let sizeChanged = shownVT == nil || current?.cols != columns || current?.rows != rows
      guard sizeChanged || snapshot.vt != shownVT else { return }
      let initialLoad = shownVT == nil && !returning
      let wasAtBottom = !initialLoad && contentOffset.y >= bottomOffset - 4
      if sizeChanged {
        let previousScale = zoomScale
        setZoomScale(1, animated: false)
        terminal.resize(cols: columns, rows: rows)
        let measured = terminal.getOptimalFrameSize().size
        let size = CGSize(width: measured.width + gridPadding, height: measured.height + gridPadding)
        terminal.frame = CGRect(origin: .zero, size: size)
        canvas.frame = terminal.frame
        contentSize = size
        terminal.layoutIfNeeded()
        fitWidth(previousScale: previousScale)
      }
      shownVT = snapshot.vt
      // RIS leaves cursor visibility intact in SwiftTerm 1.99.5 (unchanged since 1.99.4).
      // Each capture starts with a visible cursor.
      terminal.feed(text: "\u{1B}c\u{1B}[?25h" + VTSanitizer.sanitize(snapshot.vt))
      accessibilityValue = "\(columns) columns, \(rows) rows"
      if returning {
        isAccessibilityElement = true
        accessibilityIdentifier = "terminal-screen"
        accessibilityLabel = "Terminal screen"
        contentOffset = CGPoint(
          x: min(liveOffset.x, max(0, contentSize.width - bounds.width)),
          y: min(max(liveOffset.y, topOffset), bottomOffset)
        )
      } else if initialLoad || (sizeChanged && wasAtBottom), pendingTransfer == nil {
        contentOffset = CGPoint(x: contentOffset.x, y: bottomOffset)
      }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      if bounds.width != fittedWidth {
        fitWidth(previousScale: zoomScale)
      }
      displayVisibleRows()
      if let pendingTransfer {
        restore(pendingTransfer)
      }
    }

    func fitWidth(previousScale: CGFloat) {
      guard bounds.width > 0, canvas.bounds.width > 0 else { return }
      fittedWidth = bounds.width
      let fit = min(bounds.width / canvas.bounds.width, maximumZoomScale)
      let wasFitted = abs(previousScale - fittedScale) < 0.001
      fittedScale = fit
      minimumZoomScale = min(fit, 1)
      setZoomScale(wasFitted ? fit : max(minimumZoomScale, previousScale), animated: false)
    }

    #if DEBUG
      override func didMoveToWindow() {
        super.didMoveToWindow()
        experiment?.updateAttachment()
      }
    #endif
  }

#else

  /// Fallback when the app is built without SwiftTerm: the screen's text without colours, read-only,
  /// at the host's columns, pinch to zoom.
  struct TerminalScreenView: View {
    let snapshot: ScreenSnapshot
    var history: TerminalHistory?
    var shared: SessionReadingPosition?
    var transfer: SessionReadingPosition.Transfer?
    var readingSelection: ScreenSnapshot?
    var requestHistory: () -> Void = {}
    var requestOlderPage: () -> Void = {}
    var canLoadOlder = false
    var requestNewer: () -> Void = {}
    var userScrolled: (CGFloat, CGFloat) -> Void = { _, _ in }
    /// Unused here: the SwiftUI scroll view takes the floating header's inset from the safe area itself.
    var topInset: CGFloat = 0
    var liveVisible = true
    @State private var fontSize: CGFloat?
    @State private var pinchStart: CGFloat?
    @State private var atTop = true
    @State private var atBottom = true

    var body: some View {
      GeometryReader { geometry in
        let fitted = TerminalLayout.fittingFontSize(
          width: geometry.size.width, columns: TerminalLayout.clampedSize(snapshot).columns
        )
        ScrollView([.horizontal, .vertical]) {
          Text(verbatim: VTSanitizer.plainText(history?.text ?? snapshot.vt))
            .font(.system(size: fontSize ?? fitted, design: .monospaced))
            .foregroundStyle(Color(white: 0.9))
            .fixedSize()
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(SessionPaneScroll(userScrolled: userScrolled))
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top <= 0 } action: { _, top in
          atTop = top
        }
        .onScrollGeometryChange(for: Bool.self) {
          $0.visibleRect.maxY >= $0.contentSize.height
        } action: { _, bottom in atBottom = bottom }
        .simultaneousGesture(DragGesture().onEnded { drag in
          if history == nil, atTop, drag.translation.height > max(24, abs(drag.translation.width)) {
            requestHistory()
          } else if history == nil, atBottom, -drag.translation.height > max(24, abs(drag.translation.width)) {
            requestNewer()
          }
        })
        .background(Color.black)
        .simultaneousGesture(
          MagnifyGesture()
            .onChanged { value in
              let start = pinchStart ?? fontSize ?? fitted
              pinchStart = start
              fontSize = min(max(start * value.magnification, TerminalLayout.minFontSize), TerminalLayout.maxFontSize)
            }
            .onEnded { _ in pinchStart = nil }
        )
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Terminal screen")
      .accessibilityValue(String(VTSanitizer.plainText(history?.text ?? snapshot.vt)
          .prefix(WireLimits.maxTextCharacters)))
      .accessibilityIdentifier("terminal-screen")
    }
  }
#endif
