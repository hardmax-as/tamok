import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// TAM-207: the host's name never waits on reverse DNS, and stays what paired devices already know.
@Suite(.timeLimit(.minutes(5)))
struct LocalHostNamesTests {
  private final class Reads: Sendable {
    let count = Mutex(0)
  }

  private func names(
    computer: String?, host: String?, bonjour: String?, resolved: String? = nil, reads: Reads
  ) -> LocalHostNames {
    LocalHostNames(
      computerName: { computer },
      hostName: { reads.count.withLock { $0 += 1 }; return host },
      localHostName: { reads.count.withLock { $0 += 1 }; return bonjour },
      resolvedHostName: { reads.count.withLock { $0 += 100 }; return resolved }
    )
  }

  @Test func theComputerNameIsTheDefaultAndTheHostnameIsNotEvenRead() {
    let reads = Reads()
    let name = HostConfig.defaultHostName(names: names(
      computer: "Jakob's MacBook Pro", host: "macbook-pro-5.local", bonjour: "MacBook-Pro-5.local", reads: reads
    ))
    #expect(name == "Jakob's MacBook Pro")
    #expect(reads.count.withLock { $0 } == 0)
  }

  @Test func withoutAComputerNameTheKernelHostnameThenBonjourThenLocalhost() {
    let reads = Reads()
    #expect(HostConfig.defaultHostName(names: names(computer: "  ", host: "mini.local", bonjour: nil, reads: reads))
      == "mini")
    #expect(HostConfig.defaultHostName(names: names(computer: nil, host: "", bonjour: "Studio.local", reads: reads))
      == "Studio")
    #expect(HostConfig.defaultHostName(names: names(computer: nil, host: nil, bonjour: nil, reads: reads))
      == "localhost")
  }

  /// The name already paired devices know: the real default is still the ComputerName when one is set.
  @Test func theSystemDefaultIsUnchangedForAMacWithAComputerName() {
    let name = HostConfig.defaultHostName()
    if let computer = HostConfig.computerName(), !computer.trimmingCharacters(in: .whitespaces).isEmpty {
      #expect(name == HostConfig.preferredHostName(computerName: computer, hostName: ""))
    }
    // A ComputerName such as "studio.local" is kept as written; only the hostname fallback drops `.local`.
    #expect(!name.isEmpty)
    #expect(LocalHostNames.system.all().allSatisfy { !$0.isEmpty })
  }

  /// A Mac without a ComputerName keeps the label it had before this change: Foundation's resolved name, saved once.
  @Test func aRememberedLabelWinsWithoutAComputerName() {
    let reads = Reads()
    let plain = names(computer: nil, host: "studio.local", bonjour: nil, reads: reads)
    #expect(HostConfig.defaultHostName(names: plain, remembered: "studio.example.org") == "studio.example.org")
    let named = names(computer: "Studio", host: "studio.local", bonjour: nil, reads: reads)
    #expect(HostConfig.defaultHostName(names: named, remembered: "studio.example.org") == "Studio")
  }

  @Test func theEarlierLabelIsResolvedOnceAndEveryLaterStartReusesIt() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let reads = Reads()
    let plain = names(computer: nil, host: "studio.local", bonjour: nil, resolved: "studio.example.org", reads: reads)
    let environment = ["TAMOK_DATA_DIR": temp.url.path]
    // First start after the upgrade: the kernel name at once, and one background resolution to come.
    let first = try HostConfig.load(environment: environment, names: plain)
    #expect(first.hostName == "studio" && first.resolvesHostNameOnce)
    #expect(reads.count.withLock { $0 } < 100, "startup never resolves")
    let memory = HostNameMemory(directory: temp.url)
    #expect(await memory.resolveInBackground(names: plain) == "studio.example.org")
    #expect(memory.resolveOnce(names: plain) == nil, "resolved once only")
    #expect(reads.count.withLock { $0 } / 100 == 1)
    // Every later start: the remembered label, with no lookup.
    let later = try HostConfig.load(environment: environment, names: plain)
    #expect(later.hostName == "studio.example.org" && !later.resolvesHostNameOnce)
    #expect(reads.count.withLock { $0 } / 100 == 1)
    // Foundation's `.local` name is shortened as before; a ComputerName or an explicit name never resolves.
    let other = try TempDirectory()
    defer { other.cleanup() }
    let local = names(computer: nil, host: nil, bonjour: nil, resolved: "studio.local", reads: reads)
    #expect(HostNameMemory(directory: other.url).resolveOnce(names: local) == "studio")
    let named = names(computer: "Studio", host: nil, bonjour: nil, reads: reads)
    #expect(try !HostConfig.load(environment: ["TAMOK_DATA_DIR": other.url.path], names: named).resolvesHostNameOnce)
    _ = try temp.write("config.json", #"{"hostName": "lab"}"#)
    let explicit = try HostConfig.load(environment: environment, names: plain)
    #expect(explicit.hostName == "lab" && !explicit.resolvesHostNameOnce)
  }

  /// The late label replaces only the fallback: a rename made while it resolved wins, and a later unrelated setting
  /// keeps whichever name is live.
  @Test func aLateLabelNeverUndoesARenameAndLaterSettingsKeepIt() async throws {
    func service(_ directory: URL, status: HostStatusSource) throws -> HostSettingsService {
      try HostSettingsService(
        config: HostConfig(dataDirectory: directory, hostName: "studio"),
        environment: .init(home: makeTempDirectory(), executablePath: "/x/tamok-host"),
        registry: SessionRegistry(broker: PermissionBroker(timeout: .seconds(1))),
        devices: DeviceStore(directory: directory), hostStatus: status, defaultHostName: "studio"
      )
    }
    // The fallback is still live: the label replaces it, and an unrelated setting keeps the label.
    let quiet = HostStatusSource(hostName: "studio", power: { nil })
    let first = try service(makeTempDirectory(), status: quiet)
    await first.adoptResolvedDefault("studio.example.org")
    #expect(await first.live.hostName == "studio.example.org")
    #expect(await quiet.latest.hostName == "studio.example.org")
    try await first.update([SettingChange(key: HostSettingKey.pushDone, value: .bool(true))])
    #expect(await quiet.latest.hostName == "studio.example.org")
    // The user renamed the host while the lookup ran: the rename stays.
    let renamed = HostStatusSource(hostName: "studio", power: { nil })
    let second = try service(makeTempDirectory(), status: renamed)
    try await second.update([SettingChange(key: HostSettingKey.hostName, value: .string("Lab"))])
    await second.adoptResolvedDefault("studio.example.org")
    #expect(await second.live.hostName == "Lab")
    #expect(await renamed.latest.hostName == "Lab")
    try await second.update([SettingChange(key: HostSettingKey.pushDone, value: .bool(true))])
    #expect(await renamed.latest.hostName == "Lab")
    // Without a settings service, the status compares before it replaces.
    let bare = HostStatusSource(hostName: "Lab", power: { nil })
    await bare.setHostName("studio.example.org", ifStill: "studio")
    #expect(await bare.latest.hostName == "Lab")
    await bare.setHostName("studio.example.org", ifStill: "Lab")
    #expect(await bare.latest.hostName == "studio.example.org")
  }

  /// `ProcessInfo.hostName` resolves addresses through reverse DNS. Only the one background resolver may call it.
  @Test func noSourceAsksReverseDNSForTheHostName() throws {
    let root = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../..").standardizedFileURL
    var offenders: [String] = []
    for folder in [
      "packages/host/Sources",
      "packages/client/Sources",
      "packages/protocol/Sources",
      "apps/macos/Sources",
    ] {
      let enumerator = FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil)
      while let file = enumerator?.nextObject() as? URL {
        guard file.pathExtension == "swift" else { continue }
        let text = try String(contentsOf: file, encoding: .utf8)
        let uses = text.components(separatedBy: "processInfo.hostName").count - 1
        let allowed = file.lastPathComponent == "LocalHostNames.swift" ? 1 : 0
        if uses > allowed || text.contains("ProcessInfo().hostName") || text.contains("Host.current()") {
          offenders.append(file.lastPathComponent)
        }
      }
    }
    #expect(offenders.isEmpty, "\(offenders)")
  }
}
