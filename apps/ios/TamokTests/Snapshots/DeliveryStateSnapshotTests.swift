import Foundation
import SwiftUI
@testable import Tamok
import TamokProtocol
import Testing

/// What an outgoing message's bubble says (TAM-182): sending; not sent, with Retry; unconfirmed after iOS suspended
/// the app, with a read-only receipt check; and unconfirmed in the foreground, which waits for the
/// transcript. In light and dark at the default and accessibility3 sizes.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct DeliveryStateSnapshotTests {
  nonisolated static let sizes: [DynamicTypeSize] = [.large, .accessibility3]

  @Test(arguments: TamokSnapshot.Appearance.allCases, sizes)
  func outgoingStates(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    TamokSnapshot.assert(
      Self.scene,
      named: "states-\(appearance.rawValue)-\(TamokSnapshot.name(size))",
      appearance: appearance,
      size: size,
      height: size == .accessibility3 ? 900 : 420
    )
  }

  static var scene: some View {
    VStack(spacing: 16) {
      ForEach(Self.messages) { item in
        TranscriptRow(entry: item.entry, outgoing: item)
      }
    }
    .padding(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(Palette.page)
  }

  static var messages: [OutgoingMessage] {
    [
      message("Run the parser tests again", .sending),
      message("Here is the failing config", .failed),
      message("Keep the trailing comma", .unconfirmed, canCheckReceipt: true),
      message("Then update the changelog", .unconfirmed),
    ]
  }

  static func message(
    _ text: String,
    _ state: OutgoingMessage.State,
    canCheckReceipt: Bool = false
  ) -> OutgoingMessage {
    let item = OutgoingMessage(draft: text, files: [], interrupt: false, existingIDs: [])
    item.state = state
    item.canCheckReceipt = canCheckReceipt
    return item
  }
}
