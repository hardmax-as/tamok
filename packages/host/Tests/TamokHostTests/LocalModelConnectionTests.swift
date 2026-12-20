import Dispatch
import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct LocalModelConnectionTests {
  @Test(arguments: [true, false])
  func isolatedHostOmitsInventoryAndRefusesDirectReads(keeperOnly: Bool) async throws {
    let configure: (inout HostConfig) -> Void = { config in
      if keeperOnly {
        config.keeper = .init(directory: config.dataDirectory.path, only: true)
      } else {
        config.isolatedZmx = true
      }
    }
    let host = try await TestHost.start(configure: configure)
    defer { Task { await host.stop() } }
    #expect(host.runtime.server.localModels == nil)
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    let status = try await client.receive { frame -> HostStatus? in
      if case let .hostStatus(status) = frame {
        return status
      }
      return nil
    }
    #expect(status.localModelsVersion == nil)
    try await client.send(.readLocalModels(requestId: "inventory"))
    let frames = try await client.receive(until: { frames in
      frames.contains {
        if case .writeResult("inventory", _) = $0 {
          true
        } else {
          false
        }
      }
    })
    #expect(frames.contains {
      if case let .writeResult("inventory", error) = $0 {
        error?.code == .notSupported
      } else {
        false
      }
    })
    #expect(!frames.contains {
      if case .localModels = $0 {
        true
      } else {
        false
      }
    })
  }

  @Test func stopBypassesAnOccupiedInventoryReader() async throws {
    let host = try await TestHost.start(fixtureCode: "models")
    defer { Task { await host.stop() } }
    let source = try #require(host.runtime.server.localModels)
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    await withCheckedContinuation { ready in
      Task { await source.hold(ready, until: release) }
    }
    try await client.send(.readLocalModels(requestId: "inventory"))
    try await client.send(.sendKey(requestId: "stop", sessionId: "fixture:docs", key: .ctrlC))
    let first = try await client.receive { frame -> ServerFrame? in
      switch frame {
      case .localModels, .writeResult("stop", _): frame
      default: nil
      }
    }
    #expect(first == .writeResult(requestId: "stop", error: nil))
    release.signal()
    let reply = try await client.receive(until: { $0.contains(.writeResult(requestId: "inventory", error: nil)) })
    #expect(reply.contains(.localModels([])))
  }
}

private extension LocalModelSource {
  func hold(_ ready: CheckedContinuation<Void, Never>, until release: DispatchSemaphore) {
    ready.resume()
    _ = release.wait(timeout: .now() + .seconds(15))
  }
}
