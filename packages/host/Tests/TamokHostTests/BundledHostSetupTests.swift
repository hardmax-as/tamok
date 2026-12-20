#if os(macOS)
  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #endif
  import Foundation
  @testable import TamokHost
  import Testing

  /// First-time setup of the host bundled in Tamok Workspace (TAM-129): the data folder its commands use, the port a
  /// tester's Serve route points at, and the Tailscale CLI `pair` runs.
  @Suite(.timeLimit(.minutes(5)))
  struct BundledHostSetupTests {
    /// A Workspace bundle with the helper at its place, as build-dmg lays it out.
    private func workspace(in temp: TempDirectory, identifier: String) throws -> URL {
      let contents = temp.url.appending(path: "Applications/Tamok Workspace.app/Contents")
      let macOS = contents.appending(path: "Helpers/TamokHost.app/Contents/MacOS")
      try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
      let plist = try PropertyListSerialization.data(
        fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0
      )
      try plist.write(to: contents.appending(path: "Info.plist"))
      let helper = macOS.appending(path: "tamok-host")
      try Data().write(to: helper)
      return helper
    }

    @Test func theBundledHelperUsesItsLoginServicesFolderAndAnOverrideStillWins() throws {
      let temp = try TempDirectory()
      defer { temp.cleanup() }
      let helper = try workspace(in: temp, identifier: "com.example.workspace")
      let support = temp.url.appending(path: "Library/Application Support")
      #expect(BundledHelper.workspaceIdentifier(executable: helper) == "com.example.workspace")
      #expect(try BundledHelper.dataDirectory(executable: helper, support: support)?.path
        == support.appending(path: "com.example.workspace/Host").path)
      let bundled = try HostConfig.defaultDataDirectory(environment: [:], executable: helper)
      #expect(bundled.path.hasSuffix("/Library/Application Support/com.example.workspace/Host"))
      #expect(!bundled.path.hasSuffix("/Tamok"))
      let override = try HostConfig.defaultDataDirectory(
        environment: ["TAMOK_DATA_DIR": temp.url.path],
        executable: helper
      )
      #expect(override.path == temp.url.path)
      // The developer host (`~/.local/bin/tamok-host`) and a test runner keep the developer folder.
      let plain = temp.url.appending(path: ".local/bin/tamok-host")
      #expect(BundledHelper.workspaceIdentifier(executable: plain) == nil)
      #expect(try HostConfig.defaultDataDirectory(environment: [:], executable: plain).lastPathComponent == "Tamok")
      #expect(try HostConfig.defaultDataDirectory(environment: [:], executable: nil).lastPathComponent == "Tamok")
    }

    /// A helper at its place in a bundle whose identifier is missing, unreadable or not one stops: it never falls back
    /// to the developer host's folder, where `pair` would create a code the login service never reads.
    @Test func aDamagedBundleIsRefusedInsteadOfUsingTheDeveloperFolder() throws {
      for identifier in ["../../escape", "no-dots", ".hidden.app", "a..b", "com.example/../x", nil] {
        let temp = try TempDirectory()
        defer { temp.cleanup() }
        let helper = try workspace(in: temp, identifier: identifier ?? "com.example.workspace")
        if identifier == nil {
          try FileManager.default
            .removeItem(at: temp.url.appending(path: "Applications/Tamok Workspace.app/Contents/Info.plist"))
        }
        #expect(BundledHelper.placement(executable: helper) == .unidentified, "\(identifier ?? "no Info.plist")")
        #expect(throws: BundledHelper.Unidentified.self) {
          try HostConfig.defaultDataDirectory(environment: [:], executable: helper)
        }
        // An explicit folder still works, so a damaged copy can be pointed at the right data by hand.
        #expect(try HostConfig.defaultDataDirectory(environment: ["TAMOK_DATA_DIR": temp.url.path], executable: helper)
          .path == temp.url.path)
      }
    }

    @Test func theRecordedPortIsTheRunningHostsAndIsAskedForAgainWhileFree() throws {
      let temp = try TempDirectory()
      defer { temp.cleanup() }
      #expect(HostPortRecord.read(directory: temp.url) == nil)
      try HostPortRecord.write(port: 50636, pid: 4242, directory: temp.url)
      #expect(HostPortRecord.read(directory: temp.url)?.port == 50636)
      #expect(SecureFile.permissions(of: temp.url.appending(path: HostPortRecord.fileName)) == 0o600)
      // `pair` shows the port only while the host that wrote it runs.
      #expect(HostPortRecord.live(directory: temp.url) { $0 == 4242 } == 50636)
      #expect(HostPortRecord.live(directory: temp.url) { _ in false } == nil)
      // The next start asks for the same port, unless something else listens on it now.
      #expect(HostPortRecord.reusable(directory: temp.url) { _ in true } == 50636)
      #expect(HostPortRecord.reusable(directory: temp.url) { _ in false } == nil)
      try Data("garbage 99999\n".utf8).write(to: temp.url.appending(path: HostPortRecord.fileName))
      #expect(HostPortRecord.read(directory: temp.url) == nil)
      #expect(HostPortRecord.processExists(getpid()))
    }

    @Test func aPortWithAListenerIsNotFree() throws {
      let listener = try Listener()
      #expect(!HostPortRecord.loopbackPortIsFree(listener.port))
      listener.close()
      #expect(HostPortRecord.loopbackPortIsFree(listener.port))
    }

    @Test func serveAsksForTheLastPortOnlyForTheBundledServicesAnyPort() throws {
      let temp = try TempDirectory()
      defer { temp.cleanup() }
      #expect(TamokCommandLine.servePort(0, fixtures: false, directory: temp.url) == 0)
      // Port 1 needs privileges to bind, so it is never free here: the service takes a fresh port.
      try HostPortRecord.write(port: 1, pid: 4242, directory: temp.url)
      #expect(TamokCommandLine.servePort(0, fixtures: false, directory: temp.url) == 0)
      try HostPortRecord.write(port: 59871, pid: 4242, directory: temp.url)
      let free = HostPortRecord.loopbackPortIsFree(59871)
      #expect(TamokCommandLine.servePort(0, fixtures: false, directory: temp.url) == (free ? 59871 : 0))
      // An explicit port and fixture hosts are left alone.
      #expect(TamokCommandLine.servePort(47800, fixtures: false, directory: temp.url) == 47800)
      #expect(TamokCommandLine.servePort(0, fixtures: true, directory: temp.url) == 0)
    }

    @Test func pairRunsTheTailscaleCLIWorkspaceNamesOrTheOneOnPath() {
      let app = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
      let named = TailscaleCLI(environment: ["TAMOK_TAILSCALE_CLI": app])
      #expect(named.executable == app && named.prefix.isEmpty)
      let process = named.process(["serve", "status", "--json"])
      #expect(process.arguments == ["serve", "status", "--json"] && process.environment?["TAILSCALE_BE_CLI"] == "1")
      let path = TailscaleCLI(environment: [:])
      #expect(path.executable == "/usr/bin/env" && path.process(["status", "--json"]).arguments
        == ["tailscale", "status", "--json"])
      // Only an absolute path is taken; anything else falls back to PATH.
      #expect(TailscaleCLI(environment: ["TAMOK_TAILSCALE_CLI": "tailscale"]) == path)
    }
  }

  /// A loopback TCP listener on a free port, closed exactly once (by `close()` or on deinit).
  final class Listener {
    let port: Int
    private var descriptor: Int32

    init() throws {
      descriptor = socket(AF_INET, PlatformSocket.stream, 0)
      guard descriptor >= 0 else { throw POSIXError(.EMFILE) }
      var address = sockaddr_in()
      #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      #endif
      address.sin_family = sa_family_t(AF_INET)
      address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
      var length = socklen_t(MemoryLayout<sockaddr_in>.size)
      let fd = descriptor
      let bound = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
          bind(fd, pointer, length) == 0 && listen(fd, 1) == 0 && getsockname(fd, pointer, &length) == 0
        }
      }
      port = Int(UInt16(bigEndian: address.sin_port))
      guard bound else {
        PlatformC.close(fd)
        descriptor = -1
        throw POSIXError(.EADDRINUSE)
      }
    }

    func close() {
      guard descriptor >= 0 else { return }
      PlatformC.close(descriptor)
      descriptor = -1
    }

    deinit {
      close()
    }
  }

  /// The bundled service's remembered port, taken by another listener between the probe and the bind (TAM-129).
  @Suite(.timeLimit(.minutes(5)))
  struct HostPortFallbackTests {
    @Test func aRememberedPortTakenAtBindGivesWayToAFreeOne() async throws {
      let other = try Listener()
      defer { other.close() }
      let host = try await TestHost.start(port: other.port, fallsBackToAnyPort: true)
      defer { Task { await host.stop() } }
      #expect(host.port != other.port && host.port > 0)
    }

    @Test func aRequestedPortThatIsTakenStillFails() async throws {
      let other = try Listener()
      defer { other.close() }
      await #expect(throws: (any Error).self) {
        let host = try await TestHost.start(port: other.port)
        await host.stop()
      }
    }
  }
#endif
