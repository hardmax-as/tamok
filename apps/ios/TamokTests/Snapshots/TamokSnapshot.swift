import SnapshotTesting
import SwiftUI
import Testing
import UIKit

/// Snapshot tests with swift-snapshot-testing (TAM-54, docs/STACK.md "Testing"). Reference images live in
/// `apps/ios/Snapshots/<test file>/`, outside the synchronized `TamokTests` folder so they are never copied into
/// the test bundle. They are rendered in the app's process on the pinned Simulator (iPhone 18 Pro, iOS 27.2) at a
/// fixed size and 2× scale, so the device the tests run on does not change them.
///
/// Re-record after a deliberate visual change: `TAMOK_RECORD_SNAPSHOTS=1 scripts/test`, look at every changed
/// PNG in the diff, then commit them. A missing reference is recorded on the first run and fails that run.
/// On hosted CI (`TAMOK_PIXEL_SNAPSHOTS=advisory`) a mismatch is a known issue instead of a failure; see below.
enum TamokSnapshot {
  nonisolated enum Appearance: String, CaseIterable, Sendable {
    case light
    case dark

    var colorScheme: ColorScheme {
      self == .dark ? .dark : .light
    }

    var style: UIUserInterfaceStyle {
      self == .dark ? .dark : .light
    }
  }

  /// The three Dynamic Type sizes every text-heavy view is checked at.
  nonisolated static let typeSizes: [DynamicTypeSize] = [.large, .xxLarge, .accessibility3]

  static func name(_ size: DynamicTypeSize) -> String {
    switch size {
    case .large: "default"
    case .xxLarge: "xxLarge"
    case .accessibility3: "accessibility3"
    default: "\(size)"
    }
  }

  static let directory = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "Snapshots")

  /// Renders `view` at `width`×`height` points in `appearance` and `size`, and compares it with the reference
  /// image `<test>.<name>.png`. Every pixel must match to 98 % perceptually (anti-aliasing noise, not a changed
  /// word, passes).
  static func assert(
    _ view: some View,
    named name: String,
    appearance: Appearance,
    size: DynamicTypeSize = .large,
    drawHierarchyInKeyWindow: Bool = false,
    width: CGFloat = 390,
    height: CGFloat,
    fileID: StaticString = #file,
    filePath: StaticString = #filePath,
    testName: String = #function,
    line: UInt = #line,
    column: UInt = #column
  ) {
    let traits = UITraitCollection { traits in
      traits.userInterfaceStyle = appearance.style
      traits.preferredContentSizeCategory = UIContentSizeCategory(size)
      traits.displayScale = 2
    }
    let content = view
      .environment(\.colorScheme, appearance.colorScheme)
      .environment(\.dynamicTypeSize, size)
    let folder = ("\(fileID)" as NSString).lastPathComponent.replacingOccurrences(of: ".swift", with: "")
    let failure = verifySnapshot(
      of: content,
      as: .image(
        drawHierarchyInKeyWindow: drawHierarchyInKeyWindow, precision: 1, perceptualPrecision: 0.98,
        layout: .fixed(width: width, height: height), traits: traits
      ),
      named: name,
      snapshotDirectory: directory.appending(path: folder).path,
      fileID: fileID,
      file: filePath,
      testName: testName,
      line: line,
      column: column
    )
    guard let failure else { return }
    let location = SourceLocation(fileID: "\(fileID)", filePath: "\(filePath)", line: Int(line), column: Int(column))
    if pixelComparisonIsAdvisory {
      // Hosted CI renders every view (a crash or layout loop still fails the run), but its virtual GPU and OS build
      // differ from the pinned reference machine, so a pixel mismatch is reported as a known issue there. The local
      // run (`scripts/test`) stays the pixel gate.
      withKnownIssue("Pixel snapshots are gated locally; this runner renders differently", isIntermittent: true) {
        Issue.record(Comment(rawValue: failure), sourceLocation: location)
      }
    } else {
      Issue.record(Comment(rawValue: failure), sourceLocation: location)
    }
  }

  /// True when the test process runs with `TAMOK_PIXEL_SNAPSHOTS=advisory`. CI sets it through xcodebuild's
  /// `TEST_RUNNER_` prefix (`.github/workflows/ci.yml`).
  nonisolated static var pixelComparisonIsAdvisory: Bool {
    ProcessInfo.processInfo.environment["TAMOK_PIXEL_SNAPSHOTS"] == "advisory"
  }
}

private extension UIContentSizeCategory {
  static let bySize: [DynamicTypeSize: UIContentSizeCategory] = [
    .xSmall: .extraSmall, .small: .small, .medium: .medium, .large: .large, .xLarge: .extraLarge,
    .xxLarge: .extraExtraLarge, .xxxLarge: .extraExtraExtraLarge, .accessibility1: .accessibilityMedium,
    .accessibility2: .accessibilityLarge, .accessibility3: .accessibilityExtraLarge,
    .accessibility4: .accessibilityExtraExtraLarge, .accessibility5: .accessibilityExtraExtraExtraLarge,
  ]

  init(_ size: DynamicTypeSize) {
    self = Self.bySize[size] ?? .large
  }
}
