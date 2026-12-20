import Foundation
import Synchronization
import TamokProtocol
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct HostKeepAwakeTests {
  @Test func loadsDefaultOffAndPersistedModeFromConfigJson() throws {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: "tamok-keep-awake-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    #expect(HostKeepAwakeSettings.loadFromConfig(in: directory) == .off)

    try Data(#"{"keepAwakeMode":"whileWorking"}"#.utf8).write(to: directory.appending(path: "config.json"))
    #expect(HostKeepAwakeSettings.loadFromConfig(in: directory) == .whileWorking)

    try Data(#"{"keepAwakeMode":"invalid"}"#.utf8).write(to: directory.appending(path: "config.json"))
    #expect(HostKeepAwakeSettings.loadFromConfig(in: directory) == .off)
  }

  @Test func selectPersistsModeAndRollsBackOnFailure() async {
    let written = Mutex<[KeepAwakeMode]>([])
    let shouldSucceed = Mutex(true)
    let model = HostKeepAwakeSettings(
      readMode: { .off },
      writeMode: { mode in
        written.withLock { $0.append(mode) }
        return shouldSucceed.withLock { $0 }
      }
    )

    #expect(model.mode == .off && model.errorMessage == nil)
    await model.select(.whileWorking)
    #expect(model.mode == .whileWorking && model.errorMessage == nil)
    #expect(written.withLock { $0 } == [.whileWorking])

    shouldSucceed.withLock { $0 = false }
    await model.select(.always)
    #expect(model.mode == .whileWorking)
    #expect(model.errorMessage != nil)
    #expect(written.withLock { $0 } == [.whileWorking, .always])
  }
}
