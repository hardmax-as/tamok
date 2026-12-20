import SwiftUI

/// How the chat keeps its bottom in view while following.
///
/// The chat once went blank after a send in a long session: header and composer stayed, but the scroll view showed
/// nothing, with no ↓ button (still following). Each send changes the content height (the new row) and the bottom
/// inset (the composer shrinks) together; every change snapped with `scrollTo(edge: .bottom)`, which scrolls to the
/// lazy stack's *estimated* content end, while `defaultScrollAnchor(.bottom)` re-anchored the same change. The likely
/// cause: with estimated row heights, the offset landed past the rows the stack had laid out, and it drew nothing.
/// Scrolling to a sentinel view by ID makes the stack lay out the real last rows; an offset found past the end of the
/// content while following and idle is re-anchored instead of left blank.
nonisolated enum ChatBottomAnchor {
  static let id = "chat-bottom"
  /// The content's bottom padding, including the stack's spacing before the sentinel.
  static let bottomPadding: CGFloat = 16
  /// The ↓ button (44 pt) and its 16 pt margin, plus 8 pt, so the last row's caption stays clear of it.
  static let toBottomButtonClearance: CGFloat = 68
  /// Within this many points the bottom counts as exactly in view.
  static let tolerance: Double = 1

  static func bottomInset(showsToBottomButton: Bool) -> CGFloat {
    showsToBottomButton ? toBottomButtonClearance : bottomPadding
  }

  /// While following: re-anchor when the scrollable height changed and the bottom left the view, or when the offset
  /// sits past the end of the content while the user is not touching it (the stack has nothing to draw there).
  static func needsSnap(
    following: Bool,
    userScrolling: Bool,
    oldScrollableHeight: Double,
    newScrollableHeight: Double,
    distanceFromBottom: Double
  ) -> Bool {
    guard following else { return false }
    if oldScrollableHeight != newScrollableHeight, abs(distanceFromBottom) > tolerance {
      return true
    }
    return !userScrolling && distanceFromBottom < -tolerance
  }
}

/// `Dismiss` under a `.delivered` message whose transcript echo is overdue, so a row that never reconciles cannot
/// trap the reader until it is pruned. Appears once `OutgoingMessage.deliveredDismissDelay` has passed.
struct DeliveredDismissButton: View {
  let entryID: String
  let outgoing: OutgoingMessage
  let dismiss: (String) -> Void

  var body: some View {
    TimelineView(.explicit([outgoing.sentAt.addingTimeInterval(OutgoingMessage.deliveredDismissDelay)])) { _ in
      if outgoing.offersDeliveredDismiss(now: .now) {
        Button { dismiss(entryID) } label: { Text("Dismiss") }
          .font(.hanken(.caption, weight: .medium))
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityLabel("Dismiss message")
          .accessibilityIdentifier("delivery-dismiss")
      }
    }
  }
}

/// Floating jump-to-bottom control shown while the reader has scrolled away from the newest row.
struct ChatToBottomButton: View {
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: "arrow.down")
        .font(.system(size: 15, weight: .bold))
        .foregroundStyle(Palette.ink)
        .frame(width: 44, height: 44)
        .background(Palette.card, in: .circle)
        .overlay(Circle().strokeBorder(Palette.controlBorder, lineWidth: 1))
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Scroll to bottom")
    .accessibilityIdentifier("chat-to-bottom")
  }
}
