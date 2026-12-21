import SwiftUI
import UIKit

/// The composer's two arrangements of the same four views, `[field, attach, model, buttons]`, so the text field keeps
/// its identity, and with it the keyboard, when the composer opens.
///
/// - Compact: one row, attach, model, field, buttons. The placeholder gets its width before the model does.
/// - Expanded: the field on top at full width, and attach, model and buttons on the row below. Everything on that row
///   has a fixed place: neither the draft nor the agent's state moves or resizes anything but the field's height.
nonisolated struct ComposerInputLayout: Layout {
  struct Placement: Equatable {
    var size: CGSize
    var field: CGRect
    var attach: CGRect
    var model: CGRect
    var buttons: CGRect
  }

  let expanded: Bool
  /// At the accessibility text sizes the model gets its own row between the field and the buttons.
  var modelOnOwnRow = false
  /// The width the placeholder needs in the compact row.
  var placeholderWidth: CGFloat = 0
  /// The part of `buttonsWidth` that has buttons in it in the compact row. The rest belongs to the field.
  var compactButtonsWidth: CGFloat = 44

  /// Stop, the keyboard button and Send. The group is this wide in both layouts and whether or not all three show, so
  /// it only ever moves up and down, and a button that joins is in its place from the start.
  static let buttonsWidth: CGFloat = 132
  static let fieldInset: CGFloat = 12
  private static let rowHeight: CGFloat = 44

  /// The width of one line of `text` in the composer's font, measured without the live text view.
  @MainActor
  static func lineWidth(of text: String, fontSize: CGFloat) -> CGFloat {
    let descriptor = UIFontDescriptor(fontAttributes: [.family: Typography.family])
    return ceil((text as NSString).size(withAttributes: [.font: UIFont(descriptor: descriptor, size: fontSize)]).width)
  }

  /// The widest the model may be. Expanded, it does not depend on which buttons show.
  func modelWidth(total: CGFloat, attach: CGFloat) -> CGFloat {
    if modelOnOwnRow {
      return max(0, total - Self.fieldInset)
    }
    let taken = expanded ? Self.buttonsWidth : compactButtonsWidth + placeholderWidth + Self.fieldInset
    return max(0, total - attach - taken)
  }

  /// The field's place across the composer, known before its height.
  func fieldSpan(total: CGFloat, attach: CGFloat, model: CGFloat) -> (x: CGFloat, width: CGFloat) {
    if expanded {
      return (Self.fieldInset, max(0, total - 2 * Self.fieldInset))
    }
    let x = attach + model > 0 ? attach + model + 2 : 14
    return (x, max(0, total - x - compactButtonsWidth - 2))
  }

  func placement(total: CGFloat, field: CGFloat, attach: CGSize, model: CGSize, buttons: CGSize) -> Placement {
    let span = fieldSpan(total: total, attach: attach.width, model: model.width)
    let ownRow = expanded && modelOnOwnRow
    let modelRow = ownRow ? model.height : 0
    let controls = max(Self.rowHeight, attach.height, buttons.height, ownRow ? 0 : model.height)
    let row = expanded ? controls : max(controls, field)
    let rowTop = expanded ? field + modelRow : 0
    func onRow(_ x: CGFloat, _ size: CGSize) -> CGRect {
      CGRect(origin: CGPoint(x: x, y: rowTop + (row - size.height) / 2), size: size)
    }
    return Placement(
      size: CGSize(width: total, height: rowTop + row),
      field: CGRect(x: span.x, y: expanded ? 0 : (row - field) / 2, width: span.width, height: field),
      attach: onRow(0, attach),
      model: ownRow
        ? CGRect(origin: CGPoint(x: Self.fieldInset / 2, y: field), size: model) : onRow(attach.width, model),
      buttons: onRow(total - buttons.width, buttons)
    )
  }

  /// The live text view is measured once per pass: `placeSubviews` reuses what `sizeThatFits` found.
  struct Cache {
    var placement: Placement?
  }

  func makeCache(subviews _: Subviews) -> Cache {
    Cache()
  }

  func updateCache(_ cache: inout Cache, subviews _: Subviews) {
    cache.placement = nil
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
    let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 360
    let placement = measure(width: width, subviews: subviews)
    cache.placement = placement
    return placement.size
  }

  func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
    guard bounds.width.isFinite, bounds.width > 0 else { return }
    var placement = measured(cache, width: bounds.width) ?? measure(width: bounds.width, subviews: subviews)
    cache.placement = nil
    placement.size = bounds.size
    let frames = [placement.field, placement.attach, placement.model, placement.buttons]
    for (subview, frame) in zip(subviews, frames) {
      subview.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size)
      )
    }
  }

  private func measured(_ cache: Cache, width: CGFloat) -> Placement? {
    cache.placement.flatMap { abs($0.size.width - width) < 0.5 ? $0 : nil }
  }

  private func measure(width: CGFloat, subviews: Subviews) -> Placement {
    guard subviews.count == 4 else {
      return Placement(size: .zero, field: .zero, attach: .zero, model: .zero, buttons: .zero)
    }
    let attach = subviews[1].sizeThatFits(.unspecified)
    let buttons = subviews[3].sizeThatFits(.unspecified)
    let modelWidth = modelWidth(total: width, attach: attach.width)
    var model = subviews[2].sizeThatFits(ProposedViewSize(width: modelWidth, height: nil))
    model.width = min(model.width, max(modelWidth, Self.rowHeight))
    let span = fieldSpan(total: width, attach: attach.width, model: model.width)
    let field = subviews[0].sizeThatFits(ProposedViewSize(width: span.width, height: nil)).height
    return placement(total: width, field: field, attach: attach, model: model, buttons: buttons)
  }
}
