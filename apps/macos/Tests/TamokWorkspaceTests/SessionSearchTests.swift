import AppKit
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
@MainActor
struct SessionSearchTests {
  private static let root = URL(filePath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  private nonisolated static let binary = ProcessInfo.processInfo.environment["TAMOK_TEST_SEARCH_HOST"]

  @Test(.enabled(if: binary != nil))
  func returnToTheLiveConversationWithoutStartingAnother() async throws {
    let server = try DisposableHost(binary: URL(filePath: #require(Self.binary)), name: "Search fixture")
    defer { server.stop(); try? FileManager.default.removeItem(at: server.directory) }
    try Data(#"{"hostName":"Search fixture","agentSessionSearch":true}"#.utf8)
      .write(to: server.directory.appending(path: "config.json"))
    let transcripts = server.directory.appending(path: "FixtureSearch/.claude/projects/shop")
    try FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
    let name = "20000000-0000-4000-8000-000000000001.jsonl"
    let fixture = Self.root.deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "packages/host/Tests/TamokHostTests/Fixtures/search").appending(path: name)
    try FileManager.default.copyItem(at: fixture, to: transcripts.appending(path: name))
    try await server.start()
    let workspace = Workspace()
    try await workspace.pair(address: server.address, code: server.code)
    let host = try #require(workspace.hosts.first)
    let connection = try #require(host.connection)
    let viewHost = SessionSearchHost(id: host.id, name: host.identity.name, connection: connection, store: host.store)
    let menu = MenuFixture(workspace: workspace, accessible: true)
    let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    let previous = NSApp.accessibilityAttributeValue(enhanced) as? Bool ?? false
    NSApp.accessibilitySetValue(true, forAttribute: enhanced)
    defer {
      NSApp.accessibilitySetValue(previous, forAttribute: enhanced)
      menu.window.contentView = nil
    }
    var opened: HostSessionKey?
    let view = SessionSearchView(hosts: [viewHost], initialQuery: "checkout") { opened = $0 }
    menu.window.setContentSize(NSSize(width: 560, height: 430))
    menu.window.contentView = NSHostingView(rootView: view
      .background(Color(nsColor: .windowBackgroundColor))
      .environment(\.colorScheme, .dark)
      .transformEnvironment(\.accessibilityEnabled) { $0 = true })
    try await menu.eventually { menu.element("session-search-result-0") != nil }
    if let directory = SidebarSnapshotTests.output, let surface = menu.window.contentView {
      try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
      let image = try #require(surface.bitmapImageRepForCachingDisplay(in: surface.bounds))
      surface.cacheDisplay(in: surface.bounds, to: image)
      try #require(image.representation(using: .png, properties: [:]))
        .write(to: URL(filePath: directory).appending(path: "workspace-session-search.png"))
    }
    let field = try #require(menu.element { ($0 as? NSTextField)?.isEditable == true } as? NSTextField)
    try #require(menu.window.makeFirstResponder(field))
    let editor = try #require(field.currentEditor() as? NSTextView)
    try editor.keyDown(with: menu.window.key("\r", code: 36))
    try await menu.eventually { opened != nil }
    #expect(opened == HostSessionKey(hostId: host.id, sessionId: "fixture:auth"))
    try await server.assertNoWrites()
    await host.setConnected(false)
  }

  @Test(arguments: [ColorScheme.light, .dark])
  func selectedResultSnapshot(scheme: ColorScheme) throws {
    let now = Date(timeIntervalSince1970: 10000)
    let hit = AgentSearchHit(
      title: "Checkout timeout",
      snippet: "Retry the checkout request after refreshing the token.",
      agent: .codex,
      folder: "/dev/shop",
      worktree: "/dev/shop",
      project: "/dev/shop",
      messageCount: 42,
      lastActivity: now.addingTimeInterval(-720),
      sessionId: UUID()
    )
    let row = SessionSearchResultRow(hit: hit, query: "checkout", selected: true, now: now)
      .frame(width: 430, height: 112).padding(12)
      .background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.97))
      .environment(\.colorScheme, scheme).environment(\.locale, Locale(identifier: "en_US"))
    let renderer = ImageRenderer(content: row)
    renderer.scale = 1
    let actual = try NSBitmapImageRep(cgImage: #require(renderer.cgImage))
    let path = Self.root.appending(path: "Snapshots/SessionSearch/\(scheme == .dark ? "dark" : "light").png")
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_SNAPSHOTS"] == "1" {
      try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
      try #require(actual.representation(using: .png, properties: [:])).write(to: path)
    }
    let expected = try #require(NSBitmapImageRep(data: Data(contentsOf: path)))
    try #require(expected.pixelsWide == actual.pixelsWide && expected.pixelsHigh == actual.pixelsHigh)
    var changed = 0
    for y in stride(from: 0, to: actual.pixelsHigh, by: 2) {
      for x in stride(from: 0, to: actual.pixelsWide, by: 2) {
        let a = try #require(actual.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        let b = try #require(expected.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        if max(
          abs(a.redComponent - b.redComponent),
          abs(a.greenComponent - b.greenComponent),
          abs(a.blueComponent - b.blueComponent)
        ) > 0.05 {
          changed += 1
        }
      }
    }
    #expect(changed < actual.pixelsWide * actual.pixelsHigh / 800)
  }
}
