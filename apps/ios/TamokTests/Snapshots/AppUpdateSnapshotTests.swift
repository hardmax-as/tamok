import Foundation
import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// The app's own version: the inbox line for a new and a required version, and what stands in the composer's place
/// while an update is required.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct AppUpdateSnapshotTests {
  private nonisolated static let sizes: [DynamicTypeSize] = [.large, .accessibility3]

  @Test(arguments: TamokSnapshot.Appearance.allCases, sizes)
  func inboxLine(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) throws {
    let version = try #require(AppVersion("1.0.9"))
    for (name, notice) in [("available", AppUpdateNotice.available(version)), ("required", .required(version))] {
      let line = AppUpdateLine(notice: notice) {}
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.page)
      TamokSnapshot.assert(
        line, named: "\(name)-\(appearance.rawValue)-\(TamokSnapshot.name(size))", appearance: appearance, size: size,
        height: size.isAccessibilitySize ? 420 : 110
      )
    }
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases, sizes)
  func blockedComposer(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) throws {
    for state in [ComposerSnapshotTests.Case.empty, .working] {
      let model = ComposerSnapshotTests.model(state)
      model.store.writeGate.require(AppVersion("1.0.9"))
      let session = try #require(model.session)
      let scene = ZStack(alignment: .bottom) {
        Palette.page
        SessionReplyArea(session: session, model: model, voice: nil)
          .padding(.horizontal, 12)
          .padding(.bottom, 8)
      }
      TamokSnapshot.assert(
        scene, named: "\(state.rawValue)-\(appearance.rawValue)-\(TamokSnapshot.name(size))", appearance: appearance,
        size: size, height: size.isAccessibilitySize ? 420 : 140
      )
    }
  }
}
