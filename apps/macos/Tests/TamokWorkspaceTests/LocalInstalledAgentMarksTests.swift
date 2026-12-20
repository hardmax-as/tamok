import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing
import UniformTypeIdentifiers

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalInstalledAgentMarksTests {
  // MARK: - Verification & security contract

  @Test func verifiesPinnedClaudeCodexAndGeminiAppIcons() async throws {
    let root = try makeRealTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let claudeICNS = try icns128(syntheticPNG(red: 0.9, green: 0.3, blue: 0.2))
    let codexPNG = try syntheticPNG(red: 0.2, green: 0.8, blue: 0.3, size: 256)
    let geminiICNS = try icns128(syntheticPNG(red: 0.2, green: 0.3, blue: 0.9))

    var assets = LocalInstalledAgentMarks.Assets.defaults
    assets.claude.digest = LocalInstalledAgentMarks.sha256Hex(claudeICNS)
    assets.codex.digest = LocalInstalledAgentMarks.sha256Hex(codexPNG)
    assets.gemini.digest = LocalInstalledAgentMarks.sha256Hex(geminiICNS)

    try installApp(assets.claude, app: "Claude.app", bytes: claudeICNS, iconFile: "electron.icns", in: root)
    try installApp(assets.codex, app: "ChatGPT.app", bytes: codexPNG, iconFile: "AppIcon", in: root)
    try installApp(assets.gemini, app: "Gemini.app", bytes: geminiICNS, iconFile: "AppIcon", in: root)

    let store = LocalInstalledAgentMarks(directories: [root], supportDirectory: root, assets: assets)
    await store.reload()

    let claudeImg = try #require(store.image(for: .claude))
    let codexImg = try #require(store.image(for: .codex))
    let geminiImg = try #require(store.image(for: .gemini))
    #expect(claudeImg.width == 128 && codexImg.width == 128 && geminiImg.width == 128)
    #expect(try centerColor(claudeImg).redComponent > 0.8)
    #expect(try centerColor(codexImg).greenComponent > 0.7)
    #expect(try centerColor(geminiImg).blueComponent > 0.8)
  }

  @Test func rejectsDigestBundleIDAndIconFileMismatches() async throws {
    let root = try makeRealTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let claudeICNS = try icns128(syntheticPNG(red: 0.8))
    var assets = LocalInstalledAgentMarks.Assets.defaults
    assets.claude.digest = LocalInstalledAgentMarks.sha256Hex(claudeICNS)

    // 1. Default pinned digest rejects unverified bytes.
    try installApp(assets.claude, app: "Claude.app", bytes: claudeICNS, in: root)
    let unverified = LocalInstalledAgentMarks(directories: [root], supportDirectory: root)
    await unverified.reload()
    #expect(unverified.image(for: .claude) == nil)

    // 2. Wrong CFBundleIdentifier is rejected even when SHA-256 matches.
    let badBundle = root.appending(path: "bad-bundle")
    try installApp(assets.claude, app: "Claude.app", bytes: claudeICNS, bundleID: "com.example.spoof", in: badBundle)
    let badBundleStore = LocalInstalledAgentMarks(directories: [badBundle], supportDirectory: badBundle, assets: assets)
    await badBundleStore.reload()
    #expect(badBundleStore.image(for: .claude) == nil)

    // 3. Wrong CFBundleIconFile is rejected when usesBundleIcon is true.
    let badIcon = root.appending(path: "bad-icon")
    try installApp(assets.claude, app: "Claude.app", bytes: claudeICNS, iconFile: "other.icns", in: badIcon)
    let badIconStore = LocalInstalledAgentMarks(directories: [badIcon], supportDirectory: badIcon, assets: assets)
    await badIconStore.reload()
    #expect(badIconStore.image(for: .claude) == nil)
  }

  @Test func rejectsSymlinkedArtworkAncestorsAndOversizeFiles() async throws {
    let root = try makeRealTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let claudeICNS = try icns128(syntheticPNG(red: 0.8))
    var assets = LocalInstalledAgentMarks.Assets.defaults
    assets.claude.digest = LocalInstalledAgentMarks.sha256Hex(claudeICNS)
    let claudeIcon = try installApp(assets.claude, app: "Claude.app", bytes: claudeICNS, in: root)

    // 1. Symlinked icon file is rejected (O_NOFOLLOW_ANY).
    let movedIcon = root.appending(path: "outside.icns")
    try FileManager.default.moveItem(at: claudeIcon, to: movedIcon)
    try FileManager.default.createSymbolicLink(at: claudeIcon, withDestinationURL: movedIcon)
    let store = LocalInstalledAgentMarks(directories: [root], supportDirectory: root, assets: assets)
    await store.reload()
    #expect(store.image(for: .claude) == nil)

    // 2. Symlinked ancestor directory (`Resources`) is rejected (O_NOFOLLOW_ANY).
    try FileManager.default.removeItem(at: claudeIcon)
    try claudeICNS.write(to: claudeIcon)
    let resourcesDir = claudeIcon.deletingLastPathComponent()
    let movedResources = root.appending(path: "moved-resources")
    try FileManager.default.moveItem(at: resourcesDir, to: movedResources)
    try FileManager.default.createSymbolicLink(at: resourcesDir, withDestinationURL: movedResources)
    await store.reload()
    #expect(store.image(for: .claude) == nil)

    // 3. Oversize file (> 4 MiB) is rejected even when digest matches.
    let oversizeRoot = root.appending(path: "oversize")
    let huge = claudeICNS + Data(count: LocalInstalledAgentMarks.maxArtworkBytes)
    assets.codex.digest = LocalInstalledAgentMarks.sha256Hex(huge)
    try installApp(assets.codex, app: "Codex.app", bytes: huge, in: oversizeRoot)
    let oversizeStore = LocalInstalledAgentMarks(
      directories: [oversizeRoot], supportDirectory: oversizeRoot, assets: assets
    )
    await oversizeStore.reload()
    #expect(oversizeStore.image(for: .codex) == nil)
  }

  @Test func codexSupportFallbackAndGeminiAntigravityFallback() async throws {
    let root = try makeRealTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let supportDir = root.appending(path: "support")
    let marksDir = supportDir.appending(path: "Tamok/AgentMarks")
    try FileManager.default.createDirectory(at: marksDir, withIntermediateDirectories: true)
    let codexPNG = try syntheticPNG(red: 0.1, green: 0.9, blue: 0.2)
    let antigravityICNS = try icns128(syntheticPNG(red: 0.7, green: 0.2, blue: 0.8))

    var assets = LocalInstalledAgentMarks.Assets.defaults
    assets.codex.digest = LocalInstalledAgentMarks.sha256Hex(codexPNG)
    assets.antigravity.digest = LocalInstalledAgentMarks.sha256Hex(antigravityICNS)

    let fallbackFile = marksDir.appending(path: assets.codex.resource)
    try codexPNG.write(to: fallbackFile)
    let appsDir = root.appending(path: "apps")
    try installApp(
      assets.antigravity,
      app: "Antigravity.app",
      bytes: antigravityICNS,
      iconFile: "icon.icns",
      in: appsDir
    )

    let store = LocalInstalledAgentMarks(directories: [appsDir], supportDirectory: supportDir, assets: assets)
    await store.reload()
    #expect(try centerColor(#require(store.image(for: .codex))).greenComponent > 0.8)
    #expect(try centerColor(#require(store.image(for: .gemini))).blueComponent > 0.7)

    let external = root.appending(path: "external.png")
    try FileManager.default.moveItem(at: fallbackFile, to: external)
    try FileManager.default.createSymbolicLink(at: fallbackFile, withDestinationURL: external)
    await store.reload()
    #expect(store.image(for: .codex) == nil)
  }

  // MARK: - Workspace fallback priority & status bar popovers

  @Test func workspaceInstalledMarkFallsBackLocallyAndPrefersLoopbackThenRemote() async throws {
    let root = try makeRealTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let localClaudeICNS = try icns128(syntheticPNG(red: 0.9, green: 0.1, blue: 0.1))
    var assets = LocalInstalledAgentMarks.Assets.defaults
    assets.claude.digest = LocalInstalledAgentMarks.sha256Hex(localClaudeICNS)
    try installApp(assets.claude, app: "Claude.app", bytes: localClaudeICNS, in: root)

    let localMarks = LocalInstalledAgentMarks(directories: [root], supportDirectory: root, assets: assets)
    await localMarks.reload()

    let localOnly = Workspace(localAgentMarks: localMarks)
    #expect(try centerColor(#require(localOnly.installedMark(.claude))).redComponent > 0.8)
    #expect(localOnly.installedMark(.codex) == nil)

    let records = try InMemoryRecords(records: [
      savedHost(id: "remote-1", address: "https://remote.example.ts.net", name: "Remote"),
      savedHost(id: "local-1", address: "http://127.0.0.1:8787", name: "This Mac"),
    ])
    let workspace = Workspace(
      makeTransport: { _, _ in DemoHost(profile: .laptop).transportFactory()() },
      records: records,
      localAgentMarks: localMarks
    )
    await workspace.start(restoring: nil)
    let remoteHost = try #require(workspace.host("remote-1"))
    let loopbackHost = try #require(workspace.host("local-1"))

    #expect(try centerColor(#require(workspace.installedMark(.claude))).redComponent > 0.8)
    try remoteHost.store.apply(.agentMarks(InstalledAgentMarks(claude: syntheticPNG(
      red: 0.1,
      green: 0.85,
      blue: 0.1,
      size: 64
    ))))
    #expect(try centerColor(#require(workspace.installedMark(.claude))).greenComponent > 0.8)
    try loopbackHost.store.apply(.agentMarks(InstalledAgentMarks(claude: syntheticPNG(
      red: 0.1,
      green: 0.1,
      blue: 0.9,
      size: 64
    ))))
    #expect(try centerColor(#require(workspace.installedMark(.claude))).blueComponent > 0.8)

    for host in workspace.hosts {
      await host.setConnected(false)
    }
  }

  @Test func statusBarPopoversRenderWithVerifiedInstalledMarks() throws {
    _ = NSApplication.shared
    let png = try syntheticPNG(red: 0.85, green: 0.35, blue: 0.15, size: 96)
    let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
    let markImage = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    let usage = WorkspaceUsage(
      limits: UsageLimits(
        windows: [UsageWindow(id: "claude-5h", agent: "claude", windowMinutes: 300, percentUsed: 42, resetsAt: now)],
        asOf: now
      ),
      now: now
    )
    let usageRenderer = ImageRenderer(content: UsageLimitsPopover(
      usage: usage, now: now, lastUpdatedAt: now, refreshing: false,
      installedMark: { $0 == .claude ? markImage : nil }, onRefresh: {}
    ))
    usageRenderer.scale = 1
    #expect(usageRenderer.cgImage != nil)

    let row = WorkspaceTerminalResourceRow(
      id: "row-1",
      key: HostSessionKey(hostId: LocalWorkspace.hostID, sessionId: UUID().uuidString),
      title: "Claude",
      folderName: "tamok",
      folderPath: "/tmp/tamok",
      agentMark: .claude,
      backendLabel: "rosta",
      usage: nil,
      isLocal: true,
      hostName: nil
    )
    let summary = WorkspaceResourceSummary(
      rows: [row], terminalCount: 1, agentCount: 1, totalCPUPercent: 0, totalMemoryBytes: 0
    )
    let resourceRenderer = ImageRenderer(content: ResourceManagerPopover(
      summary: summary, installedMark: { $0 == .claude ? markImage : nil },
      onSelectTerminal: { _ in }, onOpenWorktreeCleanup: {}
    ))
    resourceRenderer.scale = 1
    #expect(resourceRenderer.cgImage != nil)
  }
}

private extension LocalInstalledAgentMarksTests {
  func makeRealTempDirectory() throws -> URL {
    let raw = URL(filePath: "/private/tmp/tamok-marks-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard realpath(raw.path, &buffer) != nil else { throw CocoaError(.fileReadNoSuchFile) }
    let resolved = buffer.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } }
    return try URL(filePath: #require(resolved), directoryHint: .isDirectory)
  }

  func syntheticPNG(red: CGFloat, green: CGFloat = 0.6, blue: CGFloat = 0.4, size: Int = 128) throws -> Data {
    let ctx = try #require(CGContext(
      data: nil,
      width: size,
      height: size,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    ctx.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
    let bytes = NSMutableData()
    let dest = try #require(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
    try CGImageDestinationAddImage(dest, #require(ctx.makeImage()), nil)
    try #require(CGImageDestinationFinalize(dest))
    return bytes as Data
  }

  func icns128(_ png: Data) -> Data {
    func chunk(_ tag: String, length: Int) -> Data {
      Data(tag.utf8) + withUnsafeBytes(of: UInt32(length).bigEndian) { Data($0) }
    }
    return chunk("icns", length: png.count + 16) + chunk("ic07", length: png.count + 8) + png
  }

  @discardableResult
  func installApp(
    _ asset: LocalInstalledAgentMarks.Asset,
    app: String,
    bytes: Data,
    bundleID: String? = nil,
    iconFile: String? = nil,
    in root: URL
  ) throws -> URL {
    let contents = root.appending(path: app).appending(path: "Contents")
    let resources = contents.appending(path: "Resources")
    try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
    let plist: [String: Any] = [
      "CFBundleIdentifier": bundleID ?? asset.bundleID,
      "CFBundleIconFile": iconFile ?? asset.resource,
    ]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
      .write(to: contents.appending(path: "Info.plist"))
    let icon = resources.appending(path: asset.resource)
    try bytes.write(to: icon)
    return icon
  }

  func centerColor(_ image: CGImage) throws -> NSColor {
    let rep = NSBitmapImageRep(cgImage: image)
    return try #require(rep.colorAt(x: image.width / 2, y: image.height / 2)?.usingColorSpace(.sRGB))
  }

  func savedHost(id: String, address: String, name: String) throws -> SavedWorkspaceHost {
    let endpoint = try HostEndpoint(userInput: address)
    let record = HostRecord(
      id: id,
      endpoint: endpoint,
      deviceId: "dev-\(id)",
      token: "tok-\(id)",
      hostName: name,
      pairedAt: Date(timeIntervalSince1970: 1_800_000_000)
    )
    return SavedWorkspaceHost(id: id, endpoint: endpoint, record: record)
  }
}

private final class InMemoryRecords: WorkspaceRecordStoring {
  var records: [SavedWorkspaceHost]

  init(records: [SavedWorkspaceHost]) {
    self.records = records
  }

  func load() throws -> [SavedWorkspaceHost] {
    records
  }

  func save(_ record: HostRecord) throws {
    records.removeAll { $0.id == record.id }
    records.append(SavedWorkspaceHost(id: record.id, endpoint: record.endpoint, record: record))
  }

  func delete(id: String) throws {
    records.removeAll { $0.id == id }
  }
}
