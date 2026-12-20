import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.serialized, .timeLimit(.minutes(5)))
struct LocalModelsSnapshotTests {
  @Test(arguments: TamokSnapshot.Appearance.allCases, TamokSnapshot.typeSizes)
  func models(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    let scene = LocalModelInventory(servers: [
      LocalModelServer(provider: .ollama, models: [.init(
        "example:3b",
        state: .loaded,
        sizeBytes: 3_200_000_000,
        vramBytes: 2_900_000_000,
        expiresAt: Date(timeIntervalSince1970: 1_796_558_650)
      )]),
      LocalModelServer(provider: .lmStudio, models: [.init("example-7b", state: .available)]),
      LocalModelServer(provider: .mlx, models: []),
    ])
    .padding().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Palette.page)
    .environment(\.timeZone, .gmt)
    .environment(\.locale, Locale(identifier: "en_US"))
    TamokSnapshot.assert(
      scene,
      named: "\(appearance.rawValue)-\(TamokSnapshot.name(size))",
      appearance: appearance,
      size: size,
      height: size.isAccessibilitySize ? 680 : 350
    )
  }
}
