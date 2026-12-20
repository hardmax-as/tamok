import Foundation
import TamokClient
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(2)))
struct WorkspaceMemoryOptimizationTests {
  @Test func shellEnvironmentStripsMallocSpaceEfficient() {
    let filtered = LocalShellEnvironment.filter([
      "PATH": "/usr/bin:/bin",
      "MallocSpaceEfficient": "1",
      "ZMX_SESSION": "abc",
      "ZMX_SESSION_PREFIX": "pre",
      TerminalRenderer.displayLinkVariable: "1",
    ])
    #expect(filtered == ["PATH": "/usr/bin:/bin"])
  }

  @Test func glassTextureSizesStayCompactForIdleFootprint() {
    for style in WorkspaceGlassStyle.allCases {
      let size = WorkspaceGlassTextureCache.textureSize(for: style)
      let bytes = size.width * size.height * 4
      #expect(bytes <= 128 * 128 * 4)
      if style == .reededAuroraGlass {
        #expect(size.width == 256 && size.height == 32)
      } else {
        #expect(size.width == 128 && size.height == 128)
      }
    }
  }

  @Test func memoryReliefExecutesCleanly() {
    WorkspaceMemoryRelief.reclaimIdlePages()
  }

  @Test func installedAgentMarksLoadLazilyOnDemand() async throws {
    let root = URL(filePath: "/private/tmp/tamok-lazy-marks-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let store = LocalInstalledAgentMarks(directories: [root], supportDirectory: root)
    #expect(store.images.isEmpty)
    // First demand returns nil synchronously and kicks off the off-main-actor scan cleanly.
    #expect(store.image(for: .claude) == nil)
    await store.reload()
    #expect(store.images.isEmpty)
  }
}
