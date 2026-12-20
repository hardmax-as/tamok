import SwiftUI
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct AgentMarkImageTests {
  @Test func pairedIconsAreValidatedAndKeptOnlyOnTheirHost() async throws {
    let pixel = try #require(Data(base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGNQnpIFRwzEcQDRcxIRPbXJ3QAAAABJRU5ErkJggg=="))
    let factory = FakeHostFactory { _, hello in
      hello.wantsAgentMarks == true ? .agentMarks(InstalledAgentMarks(claude: pixel, codex: pixel, gemini: pixel)) : nil
    }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "phone", wantsAgentMarks: true) { factory.make() }
    await connection.start()
    try #require(await eventually { store.agentMarks.count == 3 })
    #expect(HostStore().agentMarks.isEmpty)
    for mark in [AgentIdentity.Mark.claude, .codex, .gemini] {
      let icon = try #require(store.agentMarks[mark])
      #expect(icon.width == 4 && icon.height == 4)
      let rendered = try #require(ImageRenderer(content: AgentMarkImage(mark: mark, installed: icon)).cgImage)
      let context = try #require(CGContext(
        data: nil,
        width: 1,
        height: 1,
        bitsPerComponent: 8,
        bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ))
      context.draw(rendered, in: CGRect(x: 0, y: 0, width: 1, height: 1))
      let rgba = try #require(context.data).assumingMemoryBound(to: UInt8.self)
      #expect(Int(rgba[1]) > Int(rgba[0]) + 40 && rgba[3] == 255)
    }
    let oversized = try Data(contentsOf: #require(AgentIdentity.Mark.shell.imageURL))
    store.apply(.agentMarks(InstalledAgentMarks(
      claude: oversized,
      codex: Data(count: InstalledAgentMarks.maxBytes + 1),
      gemini: Data(count: InstalledAgentMarks.maxBytes + 1)
    )))
    #expect(store.agentMarks.isEmpty)
    store.apply(.agentMarks(InstalledAgentMarks(claude: Data("invalid".utf8), codex: pixel, gemini: pixel)))
    #expect(store.agentMarks[.claude] == nil && store.agentMarks[.codex] != nil && store.agentMarks[.gemini] != nil)
    store.apply(.agentMarks(InstalledAgentMarks(claude: pixel, codex: pixel, gemini: Data("invalid".utf8))))
    #expect(store.agentMarks[.claude] != nil && store.agentMarks[.codex] != nil && store.agentMarks[.gemini] == nil)
    await connection.stop()
    #expect(store.agentMarks.isEmpty)
  }

  @Test(arguments: AgentIdentity.Mark.allCases, [ColorScheme.light, .dark])
  func visibleAtInboxSize(mark: AgentIdentity.Mark, scheme: ColorScheme) throws {
    let dark = scheme == .dark
    let tile = AgentMarkImage(mark: mark)
      .environment(\.colorScheme, scheme)
      .environment(\.dynamicTypeSize, .large)
      .frame(width: 32, height: 32)
      .background(dark ? Color.black : Color.white)
    let renderer = ImageRenderer(content: tile)
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    let side = 64
    let context = try #require(CGContext(
      data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
    ))
    context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
    let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    let visible = (0 ..< side * side).filter { dark ? pixels[$0] > 128 : pixels[$0] < 128 }
    #expect(visible.count > 80, "The icon needs visible foreground pixels even on a matching dark or light surface.")
  }
}
