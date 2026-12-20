import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// A disposable peer namespace. Each opened handle stays bound to the generation it verified.
final class ZmxFixtureTransport: Sendable {
  static func instance(_ entry: ZmxSessionEntry) -> UUID? {
    ZmxProcessIdentity.identifier(entry, boot: "fixture boot", seconds: 100, micros: 1)
  }

  struct State {
    var children: [String: Int32] = [:]
    var generations: [String: Int] = [:]
    var replaceAfterInput = false
    var onInput: (@Sendable () -> Void)?
    var writes: [PtyWrite] = []
  }

  /// The wire format this namespace's peers speak; an open for another one fails the test.
  let abi: ZmxInstallation.ABI
  let state = Mutex(State())
  var readScreen: @Sendable () async -> String {
    screenProvider.withLock { $0 }
  }

  let finalScreen = Mutex<String?>("")
  let screenProvider = Mutex<@Sendable () async -> String>({ "" })

  init(abi: ZmxInstallation.ABI = .packed081) {
    self.abi = abi
  }

  var writes: [PtyWrite] {
    state.withLock { $0.writes }
  }

  func open(
    path: String,
    pid: Int32,
    created _: UInt64,
    shell _: Int32,
    abi: ZmxInstallation.ABI
  ) throws -> any ZmxInputPeer {
    try #require(self.abi == abi)
    let name = URL(fileURLWithPath: path).lastPathComponent
    let generation = try state.withLock { current in
      guard current.children[name, default: pid] == pid else { throw SourceError.stalePrompt }
      return current.generations[name, default: 0]
    }
    let capture: @Sendable () -> String? = { [self] in finalScreen.withLock { $0 } }
    return Peer(readScreen: readScreen, finalScreen: capture) { [self] data in
      try state.withLock { current in
        guard current.generations[name, default: 0] == generation else { throw SourceError.stalePrompt }
        current.writes.append(PtyWrite(target: name, bytes: lossyUTF8(data)))
        current.onInput?()
        if current.replaceAfterInput {
          current.generations[name, default: 0] += 1
        }
      }
    }
  }

  struct Peer: ZmxInputPeer {
    let readScreen: @Sendable () async -> String
    let finalScreen: @Sendable () -> String?
    let send: @Sendable (Data) throws -> Void
    func input(_ bytes: Data) throws {
      try send(bytes)
    }

    func inputIfClear(_ bytes: Data, validate: () throws -> Void) throws {
      try inputIfVerified(bytes, verifyScreen: { _ in }, validate: validate)
    }

    func inputIfVerified(
      _ bytes: Data,
      verifyScreen: (String) throws -> Void,
      validate: () throws -> Void
    ) throws {
      let screen = finalScreen()
      try TerminalInputCheck.requireClear(screen)
      if let screen {
        try verifyScreen(screen)
      }
      try TerminalInputCheck.write(bytes) { data in
        try validate()
        try send(data)
      }
    }

    func screen() async throws -> TerminalGrid {
      await TerminalGrid(columns: 80, rows: 24, vt: Data(readScreen().utf8))
    }
  }
}

extension ZmxSourceTests.World {
  func selection(_ name: String) async throws -> String {
    let rows = try await source.discover()
    return try #require(rows.first { $0.id.hasPrefix("zmx:" + name + "~") }?.id)
  }
}
