import TamokClient
import TamokProtocol
import UIKit

/// Sizing shared by the SwiftTerm view and the fallback.
enum TerminalLayout {
  static let minFontSize: CGFloat = 5
  static let maxFontSize: CGFloat = 24

  /// The largest font that fits the host's columns into `width`; monospaced system font cells are
  /// about 0.6 em wide.
  static func fittingFontSize(width: CGFloat, columns: Int) -> CGFloat {
    let size = (width - 8) / (CGFloat(max(columns, 1)) * 0.602)
    return min(max(size.rounded(.down), minFontSize), maxFontSize)
  }

  static func clampedSize(_ snapshot: ScreenSnapshot) -> (columns: Int, rows: Int) {
    (min(max(snapshot.columns ?? 80, 2), 500), min(max(snapshot.rows ?? 24, 1), 300))
  }
}

#if canImport(SwiftTerm)
  import SwiftTerm

  extension TerminalScreenContainer {
    private var readingLines: [String] {
      if let shownHistory {
        return VTSanitizer.plainText(shownHistory.text).components(separatedBy: "\n")
      }
      return terminal.terminalContentSnapshot(region: .viewport)?.rows.map(\.text) ?? []
    }

    func restore(_ transfer: SessionReadingPosition.Transfer?) {
      guard let transfer, transfer.id != restoredID else { return }
      guard bounds.height > 0, contentSize.height > 0 else { pendingTransfer = transfer; return }
      let lines = readingLines
      guard let index = transfer.anchor.index(in: lines) else { pendingTransfer = transfer; return }
      restoredID = transfer.id
      pendingTransfer = nil
      let offset = transfer.anchor == .live ? bottomOffset : topOffset + contentSize
        .height * CGFloat(index) / CGFloat(lines.count)
      setContentOffset(CGPoint(x: contentOffset.x, y: min(bottomOffset, max(topOffset, offset))), animated: false)
    }

    func recordSelection(_ snapshot: ScreenSnapshot?, history: TerminalHistory?) {
      guard snapshot != recordedSelection || history != recordedPage else { return }
      recordedSelection = snapshot
      recordedPage = history
      if snapshot != nil {
        rememberPosition()
      }
    }

    func rememberPosition() {
      guard let shared else { return }
      if shownHistory == nil, recordedSelection == nil, contentOffset.y >= bottomOffset - 2 {
        shared.terminalAnchor = .live
        return
      }
      let lines = readingLines
      guard !lines.isEmpty, contentSize.height > 0 else { return }
      let distance = max(0, contentOffset.y - topOffset)
      let index = min(lines.count - 1, Int(distance / contentSize.height * CGFloat(lines.count)))
      shared.terminalAnchor = .passage(lines[index], fraction: distance / max(1, bottomOffset - topOffset))
    }

    func scrollViewDidEndDragging(_: UIScrollView, willDecelerate: Bool) {
      if !willDecelerate {
        rememberPosition()
      }
    }

    func scrollViewDidEndDecelerating(_: UIScrollView) {
      rememberPosition()
    }

    func showHistory(_ page: TerminalHistory, snapshot: ScreenSnapshot) {
      let previous = zoomScale
      let previousHistory = shownHistory
      let previousOffset = contentOffset
      let previousContentHeight = contentSize.height
      let isPrependingOlder = previousHistory.map {
        !$0.text.isEmpty && page.text != $0.text && (page.text.hasSuffix($0.text) || page.older != $0.older)
      } ?? false
      if let historyView {
        historyView.removeFromSuperview()
      } else {
        liveOffset = CGPoint(x: max(0, contentOffset.x), y: max(topOffset, contentOffset.y))
      }
      shownHistory = page
      setZoomScale(1, animated: false)
      let grid = TerminalLayout.clampedSize(snapshot)
      let measured = terminal.getOptimalFrameSize().size
      let columns = min(500, max(2, page.columns ?? grid.columns))
      let cellWidth = measured.width / CGFloat(grid.columns)
      let rows = TerminalHistoryRows(
        page: page, width: cellWidth * CGFloat(columns) + gridPadding,
        rowHeight: measured.height / CGFloat(grid.rows)
      )
      historyView = rows
      terminal.isHidden = true
      canvas.addSubview(rows)
      canvas.frame = rows.frame
      contentSize = rows.frame.size
      fitWidth(previousScale: previous)
      if isPrependingOlder {
        let addedHeight = max(0, contentSize.height - previousContentHeight)
        let anchoredY = min(bottomOffset, max(topOffset, previousOffset.y + addedHeight))
        contentOffset = CGPoint(x: previousOffset.x, y: anchoredY)
      } else {
        contentOffset = CGPoint(x: liveOffset.x, y: max(topOffset, bottomOffset - 36))
      }
      isAccessibilityElement = false
      accessibilityIdentifier = "terminal-history"
      accessibilityLabel = "Terminal history"
      accessibilityValue = "\(rows.rowCount) retained rows"
      displayVisibleRows()
    }

    func displayVisibleRows() {
      guard let historyView else { return }
      historyView.display(in: convert(bounds, to: historyView))
    }

    func scrollViewWillBeginDragging(_: UIScrollView) {
      previousScrollOffset = min(max(contentOffset.y, topOffset), bottomOffset) - topOffset
      dragStartOffset = max(0, contentOffset.y + adjustedContentInset.top)
      distanceToBottom = max(0, contentSize.height + adjustedContentInset.bottom - bounds.height - contentOffset.y)
      requestedDuringDrag = false
    }

    @objc func readOnDrag() {
      let pan = panGestureRecognizer
      let singleTouch = pan.state == .ended ? pan.numberOfTouches <= 1 : pan.numberOfTouches == 1
      guard pan.state == .changed || pan.state == .ended, singleTouch, !isZooming,
            !requestedDuringDrag else { return }
      let motion = pan.translation(in: self)
      guard abs(motion.y) > abs(motion.x) else { return }
      if historyView != nil {
        if canLoadOlder, motion.y - dragStartOffset > 24 || contentOffset.y < topOffset - 24 {
          requestedDuringDrag = true
          requestOlderPage()
        }
        return
      }
      // Consume the live grid above the viewport before requesting anything beyond its top.
      if motion.y - dragStartOffset > 24 || contentOffset.y < topOffset - 24 {
        requestedDuringDrag = true
        requestHistory()
      } else if -motion.y - distanceToBottom > 24 {
        requestedDuringDrag = true
        requestNewer()
      }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
      displayVisibleRows()
      if historyView == nil, !requestedDuringDrag, scrollView.isDragging, !scrollView.isZooming,
         contentOffset.y < topOffset - 24
      {
        requestedDuringDrag = true
        requestHistory()
      } else if historyView != nil, canLoadOlder, !requestedDuringDrag,
                scrollView.isDragging || scrollView.isDecelerating,
                contentOffset.y <= topOffset + 4
      {
        requestedDuringDrag = true
        requestOlderPage()
      }
      let offset = min(max(contentOffset.y, topOffset), bottomOffset) - topOffset
      if offset != previousScrollOffset, !scrollView.isZooming,
         offset <= 1 || scrollView.isDragging || scrollView.isDecelerating
      {
        userScrolled(previousScrollOffset, offset)
      }
      previousScrollOffset = offset
    }

    func viewForZooming(in _: UIScrollView) -> UIView? {
      canvas
    }
  }
#endif
