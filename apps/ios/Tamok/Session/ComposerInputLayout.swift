import SwiftUI
import UIKit

/// Keeps `[leadingControls, draftField, trailingControls]` in one stable view-tree position while switching
/// between an inline single-line pill and a full-width stacked layout (TAM-272), so `TextField` never loses
/// keyboard focus when a draft wraps or adds a newline.
nonisolated struct ComposerInputLayout: Layout {
  struct Metrics {
    let totalWidth: CGFloat
    let leadingSize: CGSize
    let trailingSize: CGSize
    let inlineFieldSize: CGSize
    let stackedFieldSize: CGSize
    var leadingAlignmentY: CGFloat = 22
    var fieldAlignmentY: CGFloat = 22
    var trailingAlignmentY: CGFloat = 22
  }

  struct Placement: Equatable {
    let stacked: Bool
    let size: CGSize
    let leading: CGRect
    let field: CGRect
    let trailing: CGRect
  }

  struct Cache: Equatable {
    var lastWidth: CGFloat?
    var lastPlacement: Placement?

    mutating func invalidate() {
      lastWidth = nil
      lastPlacement = nil
    }

    mutating func takeReusablePlacement(for width: CGFloat) -> Placement? {
      defer { invalidate() }
      guard let lastWidth, let lastPlacement, width.isFinite, abs(lastWidth - width) < 0.5 else { return nil }
      return lastPlacement
    }

    mutating func store(width: CGFloat, placement: Placement) {
      guard width.isFinite, width > 0 else { return }
      lastWidth = width
      lastPlacement = placement
    }
  }

  let forceStacked: Bool
  let singleLineHeight: CGFloat
  let hasLeadingGlyphs: Bool
  /// Off-view single-line text width of the current draft, used to decide inline vs. stacked before
  /// probing `subviews[1]` so the live `UITextView` is measured at most once per layout pass.
  var estimatedSingleLineWidth: CGFloat = 0
  var inlineTextMargin: CGFloat = 8
  var stackedThreshold: CGFloat = 1.2
  var stackedHorizontalPadding: CGFloat = 12
  var minInlineFieldWidth: CGFloat = 80

  /// Pure off-view single-line text width using Hanken Grotesk metrics (zero `UITextView` probing).
  @MainActor
  static func estimatedSingleLineWidth(for text: String, fontSize: CGFloat) -> CGFloat {
    guard !text.isEmpty else { return 0 }
    let safeSize = fontSize.isFinite && fontSize > 0 ? fontSize : 17
    let descriptor = UIFontDescriptor(fontAttributes: [.family: Typography.family])
    let custom = UIFont(descriptor: descriptor, size: safeSize)
    let font = custom.familyName == Typography.family ? custom : UIFont.systemFont(ofSize: safeSize)
    let width = (text as NSString).size(withAttributes: [.font: font]).width
    return sanitizedDimension(ceil(width))
  }

  static func sanitizedWidth(_ raw: CGFloat?, fallback: CGFloat = 360) -> CGFloat {
    guard let raw, raw.isFinite, raw > 0 else { return fallback }
    return raw
  }

  static func sanitizedDimension(_ value: CGFloat, fallback: CGFloat = 0) -> CGFloat {
    value.isFinite && value >= 0 ? value : fallback
  }

  static func sanitizedSize(_ size: CGSize) -> CGSize {
    CGSize(width: sanitizedDimension(size.width), height: sanitizedDimension(size.height))
  }

  static func sanitizedAlignment(_ value: CGFloat, fallbackHeight: CGFloat) -> CGFloat {
    value.isFinite ? value : fallbackHeight / 2
  }

  private var safeSingleLineHeight: CGFloat {
    singleLineHeight.isFinite && singleLineHeight > 0 ? singleLineHeight : 44
  }

  func inlineFieldWidth(totalWidth: CGFloat, leadingWidth: CGFloat, trailingWidth: CGFloat) -> CGFloat {
    let width = Self.sanitizedDimension(totalWidth)
    let leading = Self.sanitizedDimension(leadingWidth)
    let trailing = Self.sanitizedDimension(trailingWidth)
    let leadingPad: CGFloat = hasLeadingGlyphs ? 2 : 14
    return width - leading - trailing - leadingPad - 2
  }

  /// Deterministic width-only stacking decision evaluated before probing `subviews[1]`, guaranteeing
  /// at most one `sizeThatFits` probe on the live `UITextView` per layout pass and zero oscillation.
  func shouldStackBeforeProbingField(availableInlineWidth: CGFloat) -> Bool {
    if forceStacked {
      return true
    }
    let safeAvailable = Self.sanitizedDimension(availableInlineWidth)
    if safeAvailable < minInlineFieldWidth {
      return true
    }
    let safeTextWidth = Self.sanitizedDimension(estimatedSingleLineWidth)
    let safeMargin = Self.sanitizedDimension(inlineTextMargin)
    return safeTextWidth > max(0, safeAvailable - safeMargin)
  }

  func shouldStack(for metrics: Metrics) -> Bool {
    let clean = sanitized(metrics)
    let available = inlineFieldWidth(
      totalWidth: clean.totalWidth,
      leadingWidth: clean.leadingSize.width,
      trailingWidth: clean.trailingSize.width
    )
    if shouldStackBeforeProbingField(availableInlineWidth: available) {
      return true
    }
    return clean.inlineFieldSize.height > safeSingleLineHeight * stackedThreshold
  }

  func placement(for metrics: Metrics) -> Placement {
    let clean = sanitized(metrics)
    if shouldStack(for: clean) {
      return stackedPlacement(for: clean)
    }
    return inlinePlacement(for: clean)
  }

  func makeCache(subviews _: Subviews) -> Cache {
    Cache()
  }

  func updateCache(_ cache: inout Cache, subviews _: Subviews) {
    cache.invalidate()
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
    guard subviews.count == 3 else { return .zero }
    let explicitWidth = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    let width = explicitWidth ?? 360
    let result = measure(width: width, subviews: subviews)
    if let explicitWidth {
      cache.store(width: explicitWidth, placement: result)
    } else {
      cache.invalidate()
    }
    return result.size
  }

  func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
    guard subviews.count == 3, bounds.width.isFinite, bounds.width > 0 else { return }
    let result = cache.takeReusablePlacement(for: bounds.width) ?? measure(width: bounds.width, subviews: subviews)
    let originX = bounds.minX.isFinite ? bounds.minX : 0
    let originY = bounds.minY.isFinite ? bounds.minY : 0
    subviews[0].place(
      at: CGPoint(x: originX + result.leading.minX, y: originY + result.leading.minY),
      proposal: ProposedViewSize(result.leading.size)
    )
    subviews[1].place(
      at: CGPoint(x: originX + result.field.minX, y: originY + result.field.minY),
      proposal: ProposedViewSize(result.field.size)
    )
    subviews[2].place(
      at: CGPoint(x: originX + result.trailing.minX, y: originY + result.trailing.minY),
      proposal: ProposedViewSize(result.trailing.size)
    )
  }
}

private nonisolated extension ComposerInputLayout {
  func sanitized(_ metrics: Metrics) -> Metrics {
    let leadingSize = Self.sanitizedSize(metrics.leadingSize)
    let trailingSize = Self.sanitizedSize(metrics.trailingSize)
    let inlineFieldSize = Self.sanitizedSize(metrics.inlineFieldSize)
    let stackedFieldSize = Self.sanitizedSize(metrics.stackedFieldSize)
    return Metrics(
      totalWidth: Self.sanitizedWidth(metrics.totalWidth, fallback: 360),
      leadingSize: leadingSize,
      trailingSize: trailingSize,
      inlineFieldSize: inlineFieldSize,
      stackedFieldSize: stackedFieldSize,
      leadingAlignmentY: Self.sanitizedAlignment(metrics.leadingAlignmentY, fallbackHeight: leadingSize.height),
      fieldAlignmentY: Self.sanitizedAlignment(metrics.fieldAlignmentY, fallbackHeight: inlineFieldSize.height),
      trailingAlignmentY: Self.sanitizedAlignment(metrics.trailingAlignmentY, fallbackHeight: trailingSize.height)
    )
  }

  func stackedPlacement(for metrics: Metrics) -> Placement {
    let fieldWidth = max(0, metrics.totalWidth - stackedHorizontalPadding * 2)
    let fieldRect = CGRect(
      x: stackedHorizontalPadding, y: 0, width: fieldWidth, height: metrics.stackedFieldSize.height
    )
    let controlsHeight = max(metrics.leadingSize.height, metrics.trailingSize.height)
    let controlsTop = fieldRect.maxY
    let leadingRect = CGRect(
      x: 0,
      y: controlsTop + (controlsHeight - metrics.leadingSize.height) / 2,
      width: metrics.leadingSize.width,
      height: metrics.leadingSize.height
    )
    let trailingRect = CGRect(
      x: max(leadingRect.maxX, metrics.totalWidth - metrics.trailingSize.width),
      y: controlsTop + (controlsHeight - metrics.trailingSize.height) / 2,
      width: metrics.trailingSize.width,
      height: metrics.trailingSize.height
    )
    return Placement(
      stacked: true,
      size: CGSize(width: metrics.totalWidth, height: controlsTop + controlsHeight),
      leading: leadingRect,
      field: fieldRect,
      trailing: trailingRect
    )
  }

  func inlinePlacement(for metrics: Metrics) -> Placement {
    let leadingPad: CGFloat = hasLeadingGlyphs ? 2 : 14
    let fieldWidth = max(
      0,
      inlineFieldWidth(
        totalWidth: metrics.totalWidth,
        leadingWidth: metrics.leadingSize.width,
        trailingWidth: metrics.trailingSize.width
      )
    )
    let anchor = max(metrics.leadingAlignmentY, max(metrics.fieldAlignmentY, metrics.trailingAlignmentY))
    let leadingY = anchor - metrics.leadingAlignmentY
    let fieldY = anchor - metrics.fieldAlignmentY
    let trailingY = anchor - metrics.trailingAlignmentY
    let height = max(
      leadingY + metrics.leadingSize.height,
      max(fieldY + metrics.inlineFieldSize.height, trailingY + metrics.trailingSize.height)
    )
    let leadingRect = CGRect(x: 0, y: leadingY, width: metrics.leadingSize.width, height: metrics.leadingSize.height)
    let fieldRect = CGRect(
      x: metrics.leadingSize.width + leadingPad, y: fieldY, width: fieldWidth, height: metrics.inlineFieldSize.height
    )
    let trailingRect = CGRect(
      x: max(fieldRect.maxX + 2, metrics.totalWidth - metrics.trailingSize.width),
      y: trailingY,
      width: metrics.trailingSize.width,
      height: metrics.trailingSize.height
    )
    return Placement(
      stacked: false,
      size: CGSize(width: metrics.totalWidth, height: height),
      leading: leadingRect,
      field: fieldRect,
      trailing: trailingRect
    )
  }

  func measure(width: CGFloat, subviews: Subviews) -> Placement {
    let safeWidth = Self.sanitizedWidth(width, fallback: 360)
    let leadingSize = Self.sanitizedSize(subviews[0].sizeThatFits(.unspecified))
    let trailingSize = Self.sanitizedSize(subviews[2].sizeThatFits(.unspecified))
    let available = inlineFieldWidth(
      totalWidth: safeWidth,
      leadingWidth: leadingSize.width,
      trailingWidth: trailingSize.width
    )
    let stackedWidth = max(0, safeWidth - stackedHorizontalPadding * 2)
    if shouldStackBeforeProbingField(availableInlineWidth: available) {
      let stackedFieldSize = Self.sanitizedSize(
        subviews[1].sizeThatFits(ProposedViewSize(width: stackedWidth, height: nil))
      )
      return stackedPlacement(for: Metrics(
        totalWidth: safeWidth, leadingSize: leadingSize, trailingSize: trailingSize,
        inlineFieldSize: .zero, stackedFieldSize: stackedFieldSize
      ))
    }
    let inlineWidth = max(0, available)
    let inlineFieldSize = Self.sanitizedSize(
      subviews[1].sizeThatFits(ProposedViewSize(width: inlineWidth, height: nil))
    )
    let leadingDims = subviews[0].dimensions(in: ProposedViewSize(leadingSize))
    let fieldDims = subviews[1].dimensions(in: ProposedViewSize(width: inlineWidth, height: inlineFieldSize.height))
    let trailingDims = subviews[2].dimensions(in: ProposedViewSize(trailingSize))
    return inlinePlacement(for: Metrics(
      totalWidth: safeWidth,
      leadingSize: leadingSize,
      trailingSize: trailingSize,
      inlineFieldSize: inlineFieldSize,
      stackedFieldSize: .zero,
      leadingAlignmentY: Self.sanitizedAlignment(
        leadingDims[VerticalAlignment.composerLine], fallbackHeight: leadingSize.height
      ),
      fieldAlignmentY: Self.sanitizedAlignment(
        fieldDims[VerticalAlignment.composerLine], fallbackHeight: inlineFieldSize.height
      ),
      trailingAlignmentY: Self.sanitizedAlignment(
        trailingDims[VerticalAlignment.composerLine], fallbackHeight: trailingSize.height
      )
    ))
  }
}
