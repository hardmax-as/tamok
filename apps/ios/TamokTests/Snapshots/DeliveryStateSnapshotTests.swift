import Foundation
import SwiftUI
@testable import Tamok
import TamokProtocol
import Testing

/// What an outgoing message's bubble says: on its way, being checked, delivered, or a problem with an icon and
/// full-size buttons (TAM-182). In light and dark at the default and accessibility3 sizes.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct DeliveryStateSnapshotTests {
  nonisolated static let sizes: [DynamicTypeSize] = [.large, .accessibility3]

  @Test(arguments: TamokSnapshot.Appearance.allCases, sizes)
  func outgoingStates(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    TamokSnapshot.assert(
      Self.scene(Self.progress, isLive: true),
      named: "states-\(appearance.rawValue)-\(TamokSnapshot.name(size))",
      appearance: appearance,
      size: size,
      height: size == .accessibility3 ? 1200 : 520
    )
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases, sizes)
  func problems(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    TamokSnapshot.assert(
      Self.scene(Self.problems, isLive: true),
      named: "\(appearance.rawValue)-\(TamokSnapshot.name(size))",
      appearance: appearance,
      size: size,
      height: size == .accessibility3 ? 1700 : 720
    )
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases, sizes)
  func offline(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    TamokSnapshot.assert(
      Self.scene(Self.offline, isLive: false),
      named: "\(appearance.rawValue)-\(TamokSnapshot.name(size))",
      appearance: appearance,
      size: size,
      height: size == .accessibility3 ? 1200 : 420
    )
  }

  static func scene(_ messages: [OutgoingMessage], isLive: Bool) -> some View {
    VStack(spacing: 16) {
      ForEach(messages) { item in
        TranscriptRow(
          entry: item.entry, outgoing: item,
          delivery: DeliveryActions(isLive: isLive, canSend: isLive, dismiss: { _ in })
        )
      }
    }
    .padding(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(Palette.page)
    .environment(\._accessibilityReduceMotion, true)
    .environment(\.locale, Locale(identifier: "en_US_POSIX"))
    .environment(\.timeZone, .gmt)
  }

  static var progress: [OutgoingMessage] {
    let slow = message("Then commit the fix", .sending)
    slow.sentAt = .distantPast
    let uploading = message("Compare these four screenshots", .sending)
    uploading.upload = UploadProgress(status: "Uploading 2 of 4 (60%)…", fraction: 0.4)
    return [
      message("Run the parser tests again", .sending),
      uploading,
      slow,
      message("Keep the trailing comma", .unconfirmed, canCheckReceipt: true),
      message("Push when it is green", .delivered),
    ]
  }

  static var problems: [OutgoingMessage] {
    let refused = message("Rename the option too", .failed)
    refused.receiptRefusal = "The agent is waiting for an answer. Answer it, then tap Retry."
    let paused = message("Compare these four screenshots", .failed)
    paused.receiptRefusal = OutgoingMessage.expiredMessage
    return [
      message("Here is the failing config", .failed),
      refused,
      paused,
      message("Then update the changelog", .unconfirmed),
    ]
  }

  static var offline: [OutgoingMessage] {
    [
      message("Run the parser tests again", .sending),
      message("Keep the trailing comma", .unconfirmed, canCheckReceipt: true),
      message("Here is the failing config", .failed),
    ]
  }

  static func message(
    _ text: String,
    _ state: OutgoingMessage.State,
    canCheckReceipt: Bool = false
  ) -> OutgoingMessage {
    // A delivered message shows its time.
    let createdAt = Date(timeIntervalSince1970: 1_800_000_000)
    let item = OutgoingMessage(draft: text, files: [], interrupt: false, existingIDs: [], createdAt: createdAt)
    item.state = state
    item.canCheckReceipt = canCheckReceipt
    return item
  }
}
