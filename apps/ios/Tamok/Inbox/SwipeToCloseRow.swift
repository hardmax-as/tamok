import SwiftUI
import UIKit

/// Reveals a trailing red Close action on a left horizontal swipe without hijacking vertical scroll or opening the row.
/// Never closes on full swipe: tapping the revealed button always routes to `CloseSessionSheet` for explicit
/// confirmation.
struct SwipeToCloseRow<Content: View>: View {
  let enabled: Bool
  let onOpen: () -> Void
  let onClose: () -> Void
  @ViewBuilder let content: () -> Content

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var offset: CGFloat = 0
  @State private var open = false
  @State private var dragging = false
  @State private var suppressTapUntil = ContinuousClock.now

  private let revealWidth: CGFloat = 78

  var body: some View {
    if !enabled {
      rowButton
    } else {
      rowButton
        .contentShape(Rectangle())
        .offset(x: offset)
        .gesture(
          HorizontalSwipePanGesture(
            isOpen: open,
            onBegan: {
              dragging = true
            },
            onChanged: { dx in
              let base: CGFloat = open ? -revealWidth : 0
              offset = min(0, max(-revealWidth - 18, base + dx))
            },
            onEnded: { dx, velocityX in
              dragging = false
              suppressTapUntil = ContinuousClock.now + .milliseconds(350)
              let base: CGFloat = open ? -revealWidth : 0
              let projected = base + dx + velocityX * 0.14
              snap(open: projected < -revealWidth * 0.45)
            },
            onCancelled: {
              dragging = false
              suppressTapUntil = ContinuousClock.now + .milliseconds(250)
              snap(open: open)
            }
          )
        )
        .overlay(alignment: .trailing) {
          if offset < -2 || open {
            let revealedWidth = max(0, min(revealWidth - 6, -offset - 6))
            Button {
              snap(open: false)
              onClose()
            } label: {
              VStack(spacing: 4) {
                Image(systemName: "xmark")
                  .font(.system(size: 16, weight: .bold))
                Text("Close")
                  .font(.hanken(.caption2, weight: .semibold))
              }
              .foregroundStyle(.white)
              .frame(width: revealWidth - 6)
              .frame(maxHeight: .infinity)
              .background(Color.red.gradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
              .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .frame(width: revealedWidth, alignment: .trailing)
            .clipped()
            .padding(.vertical, 2)
            .accessibilityLabel("Close terminal")
            .accessibilityIdentifier("swipe-close-action")
          }
        }
        .clipped()
    }
  }

  private var rowButton: some View {
    Button {
      if open {
        snap(open: false)
        return
      }
      guard !dragging, ContinuousClock.now >= suppressTapUntil else { return }
      onOpen()
    } label: {
      content()
    }
    .buttonStyle(SessionRowButtonStyle())
  }

  private func snap(open shouldOpen: Bool) {
    open = shouldOpen
    let target: CGFloat = shouldOpen ? -revealWidth : 0
    if reduceMotion {
      offset = target
    } else {
      withAnimation(.snappy(duration: 0.22)) {
        offset = target
      }
    }
  }
}

/// UIKit pan recognizer that only begins on clearly horizontal swipes, immediately yields vertical drags to the
/// enclosing ScrollView, and cancels touches in the row so a horizontal swipe never activates the row button.
private struct HorizontalSwipePanGesture: UIGestureRecognizerRepresentable {
  let isOpen: Bool
  let onBegan: () -> Void
  let onChanged: (CGFloat) -> Void
  let onEnded: (CGFloat, CGFloat) -> Void
  let onCancelled: () -> Void

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    var isOpen = false

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
      let velocity = pan.velocity(in: pan.view)
      guard abs(velocity.x) > abs(velocity.y) * 1.25 else { return false }
      return isOpen || velocity.x < 0
    }

    func gestureRecognizer(
      _: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
    ) -> Bool {
      false
    }
  }

  func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator {
    Coordinator()
  }

  func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
    let pan = UIPanGestureRecognizer()
    pan.cancelsTouchesInView = true
    pan.delaysTouchesBegan = false
    pan.maximumNumberOfTouches = 1
    pan.delegate = context.coordinator
    context.coordinator.isOpen = isOpen
    return pan
  }

  func updateUIGestureRecognizer(_: UIPanGestureRecognizer, context: Context) {
    context.coordinator.isOpen = isOpen
  }

  func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context _: Context) {
    let dx = recognizer.translation(in: recognizer.view).x
    let vx = recognizer.velocity(in: recognizer.view).x
    switch recognizer.state {
    case .began:
      onBegan()
      onChanged(dx)
    case .changed:
      onChanged(dx)
    case .ended:
      onEnded(dx, vx)
    case .cancelled, .failed:
      onCancelled()
    default:
      break
    }
  }
}
