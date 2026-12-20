import TamokClient
import TamokProtocol
import UIKit

/// The canvas can span hundreds of rows. Only visible rows need text backing layers.
final class TerminalHistoryRows: UIView {
  private let lines: [Substring]
  private let rowHeight: CGFloat
  private let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  private var labels: [Int: UILabel] = [:]
  var rowCount: Int {
    lines.count
  }

  init(page: TerminalHistory, width: CGFloat, rowHeight: CGFloat) {
    let plain = VTSanitizer.plainText(page.text)
    lines = Array(
      plain.split(separator: "\n", omittingEmptySubsequences: false)
        .prefix(TerminalHistoryReading.maxAccumulatedRows)
    )
    self.rowHeight = max(1, rowHeight)
    super.init(frame: CGRect(x: 0, y: 0, width: width, height: CGFloat(lines.count) * self.rowHeight))
    clipsToBounds = true
  }

  @available(*, unavailable)
  required init?(coder _: NSCoder) {
    nil
  }

  func display(in viewport: CGRect) {
    guard viewport.minY.isFinite, viewport.maxY.isFinite else { return }
    let first = max(0, min(rowCount, Int(floor(viewport.minY / rowHeight)) - 1))
    let end = min(rowCount, max(first, Int(ceil(viewport.maxY / rowHeight)) + 1))
    let visible = first ..< end
    for index in labels.keys where !visible.contains(index) {
      labels.removeValue(forKey: index)?.removeFromSuperview()
    }
    for index in visible where labels[index] == nil {
      let label = UILabel(frame: CGRect(x: 0, y: CGFloat(index) * rowHeight, width: bounds.width, height: rowHeight))
      label.font = font
      label.textColor = UIColor(white: 0.9, alpha: 1)
      label.lineBreakMode = .byClipping
      label.text = String(lines[index])
      labels[index] = label
      addSubview(label)
    }
  }
}
