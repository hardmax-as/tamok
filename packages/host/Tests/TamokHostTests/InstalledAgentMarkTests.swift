#if canImport(ImageIO) && canImport(UniformTypeIdentifiers)
  #if canImport(CryptoKit)
    import CryptoKit
  #else
    import Crypto
  #endif
  import Foundation
  import ImageIO
  @testable import TamokHost
  import TamokProtocol
  import Testing
  import UniformTypeIdentifiers

  @Suite(.timeLimit(.minutes(5)))
  struct InstalledAgentMarkTests {
    private func install(
      _ asset: InstalledAgentMarkSource.Asset,
      app: String,
      bytes: Data,
      iconFile: String = "electron.icns",
      in root: URL
    ) throws -> URL {
      let contents = root.appending(path: app).appending(path: "Contents")
      let resources = contents.appending(path: "Resources")
      try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
      let plist = ["CFBundleIdentifier": asset.bundleID, "CFBundleIconFile": iconFile]
      try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        .write(to: contents.appending(path: "Info.plist"))
      let icon = resources.appending(path: asset.resource)
      try bytes.write(to: icon)
      return icon
    }

    private func syntheticIcon(red: CGFloat = 0.2) throws -> Data {
      let ctx = try #require(CGContext(
        data: nil,
        width: 128,
        height: 128,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ))
      ctx.setFillColor(CGColor(srgbRed: red, green: 0.7, blue: 0.4, alpha: 1))
      ctx.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
      let bytes = NSMutableData()
      let out = try #require(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
      try CGImageDestinationAddImage(out, #require(ctx.makeImage()), nil)
      try #require(CGImageDestinationFinalize(out))
      return bytes as Data
    }

    /// One 128 × 128 PNG representation inside an ICNS container.
    private func icns128(_ png: Data) -> Data {
      func header(_ tag: String, length: Int) -> Data {
        Data(tag.utf8) + withUnsafeBytes(of: UInt32(length).bigEndian) { Data($0) }
      }
      return header("icns", length: png.count + 16) + header("ic07", length: png.count + 8) + png
    }

    @Test func pairedHelloGetsBothLocalProviderPNGs() async throws {
      let root = try URL(filePath: #require(FileAccessPolicy.realPath(makeTempDirectory().path)))
      defer { try? FileManager.default.removeItem(at: root) }
      let png = try syntheticIcon()
      let icns = icns128(png)
      let codexPNG = try syntheticIcon(red: 0.8)
      var claude = InstalledAgentMarkSource.Asset.claude
      var codex = InstalledAgentMarkSource.Asset.codex
      claude.digest = SHA256.hash(data: icns).map { String(format: "%02x", $0) }.joined()
      codex.digest = SHA256.hash(data: codexPNG).map { String(format: "%02x", $0) }.joined()
      _ = try install(claude, app: "Claude.app", bytes: icns, in: root)
      let codexURL = try install(codex, app: "ChatGPT.app", bytes: codexPNG, in: root)
      let source = InstalledAgentMarkSource(directories: [root], supportDirectory: root, claude: claude, codex: codex)
      let host = try await TestHost.start(agentMarks: source)
      defer { Task { await host.stop() } }
      let device = try await host.pairDevice()
      let client = host.connect(token: device.token)
      defer { client.close() }
      var hello = Hello(deviceId: device.deviceId, lastSeq: nil)
      hello.wantsAgentMarks = true
      try await client.send(.hello(hello))
      let marks: InstalledAgentMarks = try await client.receive(matching: {
        if case let .agentMarks(value) = $0 {
          return value
        }
        return nil
      })
      #expect(marks.claude != marks.codex)
      for bytes in [marks.claude, marks.codex] {
        let data = try #require(bytes)
        #expect(data.count <= InstalledAgentMarks.maxBytes)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetType(source) == UTType.png.identifier as CFString)
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 96 && image.height == 96)
      }
      // A unified app can have a generic main icon. Only its specific Codex resource qualifies.
      try FileManager.default.moveItem(
        at: codexURL,
        to: codexURL.deletingLastPathComponent().appending(path: "electron.icns")
      )
      let missing = InstalledAgentMarkSource(directories: [root], supportDirectory: root, claude: claude, codex: codex)
      #expect(await missing.read().codex == nil)
    }

    @Test func rejectsUnverifiedArtworkAndSymlinks() async throws {
      let root = try URL(filePath: #require(FileAccessPolicy.realPath(makeTempDirectory().path)))
      defer { try? FileManager.default.removeItem(at: root) }
      let png = try syntheticIcon()
      var asset = InstalledAgentMarkSource.Asset.codex
      let icon = try install(asset, app: "Codex.app", bytes: png, in: root)
      #expect(await InstalledAgentMarkSource(directories: [root], supportDirectory: root).read().codex == nil)
      asset.digest = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
      let target = root.appending(path: "elsewhere.png")
      try FileManager.default.moveItem(at: icon, to: target)
      try FileManager.default.createSymbolicLink(at: icon, withDestinationURL: target)
      #expect(await InstalledAgentMarkSource(directories: [root], supportDirectory: root, codex: asset).read()
        .codex == nil)
    }

    @Test func cliOnlyCodexUsesThePinnedSupportFile() async throws {
      let root = try URL(filePath: #require(FileAccessPolicy.realPath(makeTempDirectory().path)))
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appending(path: "Tamok/AgentMarks")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      var asset = InstalledAgentMarkSource.Asset.codex
      let png = try syntheticIcon()
      asset.digest = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
      let icon = directory.appending(path: asset.resource)
      try png.write(to: icon)
      let marks = await InstalledAgentMarkSource(directories: [], supportDirectory: root, codex: asset).read()
      let data = try #require(marks.codex)
      let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
      let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
      #expect(image.width == 96 && image.height == 96)
      #expect(marks.claude == nil)
      #expect(await InstalledAgentMarkSource(directories: [], supportDirectory: root).read().codex == nil)
    }

    @Test func codexSupportFileRejectsOversizeAndSymlinkedPaths() async throws {
      let root = try URL(filePath: #require(FileAccessPolicy.realPath(makeTempDirectory().path)))
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appending(path: "Tamok/AgentMarks")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      var asset = InstalledAgentMarkSource.Asset.codex
      let png = try syntheticIcon()
      let target = root.appending(path: "target.png")
      try png.write(to: target)
      asset.digest = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
      let icon = directory.appending(path: asset.resource)
      try FileManager.default.createSymbolicLink(at: icon, withDestinationURL: target)
      #expect(await InstalledAgentMarkSource(directories: [], supportDirectory: root, codex: asset).read().codex == nil)

      try FileManager.default.removeItem(at: icon)
      try png.write(to: icon)
      let real = root.appending(path: "moved")
      try FileManager.default.moveItem(at: directory, to: real)
      try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: real)
      #expect(await InstalledAgentMarkSource(directories: [], supportDirectory: root, codex: asset).read().codex == nil)

      try FileManager.default.removeItem(at: directory)
      try FileManager.default.moveItem(at: real, to: directory)
      let large = png + Data(count: 4 * 1024 * 1024)
      try large.write(to: icon)
      asset.digest = SHA256.hash(data: large).map { String(format: "%02x", $0) }.joined()
      #expect(await InstalledAgentMarkSource(directories: [], supportDirectory: root, codex: asset).read().codex == nil)
    }

    @Test func geminiPrefersGeminiAppOnPairedHello() async throws {
      let root = try URL(filePath: #require(FileAccessPolicy.realPath(makeTempDirectory().path)))
      defer { try? FileManager.default.removeItem(at: root) }
      let geminiICNS = try icns128(syntheticIcon(red: 0.15))
      let antigravityICNS = try icns128(syntheticIcon(red: 0.85))
      var gemini = InstalledAgentMarkSource.Asset.gemini
      var antigravity = InstalledAgentMarkSource.Asset.antigravity
      gemini.digest = SHA256.hash(data: geminiICNS).map { String(format: "%02x", $0) }.joined()
      antigravity.digest = SHA256.hash(data: antigravityICNS).map { String(format: "%02x", $0) }.joined()

      // Gemini.app omits the ".icns" suffix in CFBundleIconFile ("AppIcon" -> AppIcon.icns).
      _ = try install(gemini, app: "Gemini.app", bytes: geminiICNS, iconFile: "AppIcon", in: root)
      _ = try install(antigravity, app: "Antigravity.app", bytes: antigravityICNS, iconFile: "icon.icns", in: root)

      let source = InstalledAgentMarkSource(
        directories: [root], supportDirectory: root, gemini: gemini, antigravity: antigravity
      )
      let host = try await TestHost.start(agentMarks: source)
      defer { Task { await host.stop() } }
      let device = try await host.pairDevice()
      let client = host.connect(token: device.token)
      defer { client.close() }
      var hello = Hello(deviceId: device.deviceId, lastSeq: nil)
      hello.wantsAgentMarks = true
      try await client.send(.hello(hello))
      let marks: InstalledAgentMarks = try await client.receive(matching: {
        if case let .agentMarks(value) = $0 {
          return value
        }
        return nil
      })
      let primaryData = try #require(marks.gemini)
      #expect(primaryData.count <= InstalledAgentMarks.maxBytes)
      let primarySource = try #require(CGImageSourceCreateWithData(primaryData as CFData, nil))
      let primaryImage = try #require(CGImageSourceCreateImageAtIndex(primarySource, 0, nil))
      #expect(primaryImage.width == 96 && primaryImage.height == 96)
      let fallbackOnly = await InstalledAgentMarkSource(
        directories: [root], supportDirectory: root, antigravity: antigravity
      ).read()
      #expect(primaryData != fallbackOnly.gemini)
    }

    @Test func geminiFallsBackToAntigravityAndRefusesUnverified() async throws {
      let root = try URL(filePath: #require(FileAccessPolicy.realPath(makeTempDirectory().path)))
      defer { try? FileManager.default.removeItem(at: root) }
      let geminiICNS = try icns128(syntheticIcon(red: 0.15))
      let antigravityICNS = try icns128(syntheticIcon(red: 0.85))
      var gemini = InstalledAgentMarkSource.Asset.gemini
      var antigravity = InstalledAgentMarkSource.Asset.antigravity
      gemini.digest = SHA256.hash(data: geminiICNS).map { String(format: "%02x", $0) }.joined()
      antigravity.digest = SHA256.hash(data: antigravityICNS).map { String(format: "%02x", $0) }.joined()

      let geminiIcon = try install(gemini, app: "Gemini.app", bytes: geminiICNS, iconFile: "AppIcon", in: root)
      let antigravityIcon = try install(
        antigravity, app: "Antigravity.app", bytes: antigravityICNS, iconFile: "icon.icns", in: root
      )
      let primary = try #require(await InstalledAgentMarkSource(
        directories: [root], supportDirectory: root, gemini: gemini, antigravity: antigravity
      ).read().gemini)

      // Digest mismatch on Gemini.app falls back to Antigravity.app.
      try icns128(syntheticIcon(red: 0.5)).write(to: geminiIcon)
      let fallback = try #require(await InstalledAgentMarkSource(
        directories: [root], supportDirectory: root, gemini: gemini, antigravity: antigravity
      ).read().gemini)
      #expect(fallback != primary && fallback.count <= InstalledAgentMarks.maxBytes)

      // Absent Gemini.app also falls back to Antigravity.app.
      try FileManager.default.removeItem(at: root.appending(path: "Gemini.app"))
      #expect(await InstalledAgentMarkSource(
        directories: [root], supportDirectory: root, gemini: gemini, antigravity: antigravity
      ).read().gemini == fallback)

      // Unverified digest and symlinks are refused (nil -> clients keep bundled fallback).
      #expect(await InstalledAgentMarkSource(directories: [root], supportDirectory: root).read().gemini == nil)
      let target = root.appending(path: "moved.icns")
      try FileManager.default.moveItem(at: antigravityIcon, to: target)
      try FileManager.default.createSymbolicLink(at: antigravityIcon, withDestinationURL: target)
      #expect(await InstalledAgentMarkSource(
        directories: [root], supportDirectory: root, gemini: gemini, antigravity: antigravity
      ).read().gemini == nil)
    }
  }
#endif
