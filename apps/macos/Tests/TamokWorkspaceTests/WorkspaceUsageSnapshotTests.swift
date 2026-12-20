import AppKit
import SwiftUI
import TamokProtocol
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct WorkspaceUsageSnapshotTests {
  enum Variant: String, CaseIterable { case light, dark, largeText, noData }

  @Test(arguments: Variant.allCases)
  func statusBar(variant: Variant) throws {
    let now = WorkspaceUsageTests.now
    let windows = [
      WorkspaceUsageTests.window("claude", 54), WorkspaceUsageTests.window("codex", 81),
      WorkspaceUsageTests.window("opencode", 96),
    ]
    let usage = WorkspaceUsage(limits: variant == .noData ? nil : UsageLimits(windows: windows, asOf: now), now: now)
    let dark = variant == .dark
    // The narrow band of window content above the bar also shows whether an empty bar reserves any space.
    // The bar has no surface of its own (TAM-175). In the window it sits on the main area's surface; the snapshot
    // uses that surface's solid form, since ImageRenderer draws no glass.
    let view = VStack(spacing: 0) {
      Color.gray.frame(height: 8)
      WorkspaceUsageBar(usage: usage) {}
        .background(dark ? Color.black : Color.white)
    }
    .frame(width: 480)
    .environment(\.colorScheme, dark ? .dark : .light)
    .environment(\.locale, Locale(identifier: "en_US"))
    .environment(\.dynamicTypeSize, variant == .largeText ? .accessibility3 : .large)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    let actual = try #require(renderer.cgImage)
    if variant == .noData {
      #expect(actual.height == 16)
    }
    let directory = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "Snapshots/WorkspaceUsage")
    let file = directory.appending(path: variant.rawValue + ".png")
    try WorkspaceSnapshot.assert(actual, file: file)
  }
}
