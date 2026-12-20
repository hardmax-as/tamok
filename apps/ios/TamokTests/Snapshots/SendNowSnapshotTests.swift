import Foundation
import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Send now (TAM-184): a message waiting in the agent's queue with its Send now, the same bubble when the agent cannot
/// take it now, and the bar above the composer in Terminal. Light and dark at the default and accessibility3 sizes.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct SendNowSnapshotTests {
  static let queued = TranscriptEntry(
    id: "queue:1", role: .user, text: "Also list the breaking changes first.",
    timestamp: Date(timeIntervalSince1970: 0), kind: .queued
  )

  nonisolated static let sizes: [DynamicTypeSize] = [.large, .accessibility3]

  @Test(arguments: TamokSnapshot.Appearance.allCases, sizes)
  func queuedBubble(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    for (name, sendNow) in [("send-now", { () }), ("waiting", nil)] as [(String, (() -> Void)?)] {
      TamokSnapshot.assert(
        Self.page(TranscriptRow(entry: Self.queued, sendNow: sendNow)),
        named: "\(name)-\(appearance.rawValue)-\(TamokSnapshot.name(size))",
        appearance: appearance,
        size: size,
        height: size == .accessibility3 ? 520 : 180
      )
    }
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases, sizes)
  func composerBar(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    TamokSnapshot.assert(
      Self.page(QueuedSendNowBar(count: 2) {}),
      named: "bar-\(appearance.rawValue)-\(TamokSnapshot.name(size))",
      appearance: appearance,
      size: size,
      height: size == .accessibility3 ? 220 : 120
    )
  }

  static func page(_ content: some View) -> some View {
    ZStack {
      Palette.page
      content.padding(.horizontal, 16)
    }
    .environment(\.timeZone, .gmt)
    .environment(\.locale, Locale(identifier: "en_GB"))
  }
}
