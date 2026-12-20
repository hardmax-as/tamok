import AppKit
import SwiftUI
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct LocalModelsSnapshotTests {
  @Test(arguments: [false, true])
  func modelList(dark: Bool) throws {
    let view = LocalModelInventory(servers: [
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
    .padding().frame(width: 400, alignment: .leading)
    .background(dark ? Color.black : Color.white)
    .environment(\.colorScheme, dark ? .dark : .light)
    .environment(\.timeZone, .gmt)
    .environment(\.locale, Locale(identifier: "en_US"))
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    let actual = try #require(renderer.cgImage)
    let directory = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "Snapshots/LocalModels")
    try WorkspaceSnapshot.assert(actual, file: directory.appending(path: dark ? "dark.png" : "light.png"))
  }
}
