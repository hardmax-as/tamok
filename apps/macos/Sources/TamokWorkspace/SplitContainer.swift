import AppKit
import SwiftUI

/// One or two splits side by side or stacked. Two splits divide at the layout's leading share, so a
/// new split opens at half the window. Dragging the divider changes the share when the drag ends.
struct SplitContainer<Content: View>: View {
  let splits: [WorkspaceLayout.Split]
  let stacked: Bool
  let share: Double
  let resize: (Double) -> Void
  @ViewBuilder let content: (WorkspaceLayout.Split) -> Content
  @State private var dragShare: Double?
  @State private var dragStart: Double?
  @State private var cursorPushed = false

  static var dividerThickness: CGFloat {
    1
  }

  static func minimumExtent(stacked: Bool) -> CGFloat {
    stacked ? 120 : 225
  }

  /// The leading split's width (or height). Each split keeps its minimum while the window allows it.
  static func leadingExtent(total: CGFloat, share: Double, minimum: CGFloat) -> CGFloat {
    let room = max(0, total - dividerThickness)
    guard room >= minimum * 2 else { return (room / 2).rounded() }
    return min(max((room * share).rounded(), minimum), room - minimum)
  }

  var body: some View {
    GeometryReader { geometry in
      let total = stacked ? geometry.size.height : geometry.size.width
      let lead = Self.leadingExtent(
        total: total, share: dragShare ?? share, minimum: Self.minimumExtent(stacked: stacked)
      )
      let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
      layout {
        ForEach(Array(splits.enumerated()), id: \.element.id) { position, split in
          let fixed = splits.count == 2 && position == 0 ? lead : nil
          content(split)
            .frame(
              minWidth: stacked ? nil : fixed, maxWidth: stacked ? .infinity : fixed ?? .infinity,
              minHeight: stacked ? fixed : nil, maxHeight: stacked ? fixed ?? .infinity : .infinity
            )
          if splits.count == 2, position == 0 {
            divider(total: total, lead: lead)
          }
        }
      }
    }
  }

  /// The divider follows the pointer while dragging; the layout keeps the share when the drag ends.
  private func drag(lead: CGFloat, room: CGFloat) -> some Gesture {
    DragGesture(minimumDistance: 1, coordinateSpace: .global)
      .onChanged { drag in
        let start = dragStart ?? Double(lead / room)
        dragStart = start
        let moved = stacked ? drag.translation.height : drag.translation.width
        dragShare = start + Double(moved / room)
      }
      .onEnded { _ in
        if let dragShare {
          resize(dragShare)
        }
        dragShare = nil
        dragStart = nil
      }
  }

  private func divider(total: CGFloat, lead: CGFloat) -> some View {
    let room = max(1, total - Self.dividerThickness)
    return Rectangle()
      .fill(Color(nsColor: .separatorColor))
      .frame(width: stacked ? nil : Self.dividerThickness, height: stacked ? Self.dividerThickness : nil)
      .overlay {
        Color.clear
          .frame(width: stacked ? nil : 7, height: stacked ? 7 : nil)
          .contentShape(Rectangle())
          .onHover { inside in
            guard inside != cursorPushed else { return }
            cursorPushed = inside
            if inside {
              (stacked ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight).push()
            } else {
              NSCursor.pop()
            }
          }
          .onDisappear {
            if cursorPushed {
              cursorPushed = false
              NSCursor.pop()
            }
          }
          .gesture(drag(lead: lead, room: room))
      }
      .accessibilityElement()
      .accessibilityLabel("Split divider")
      .accessibilityValue(Text(verbatim: "\(Int((share * 100).rounded())) percent"))
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: resize(share + 0.05)
        case .decrement: resize(share - 0.05)
        @unknown default: break
        }
      }
      .accessibilityIdentifier("reader.splitDivider")
  }
}
