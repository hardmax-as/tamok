import Foundation
@testable import TamokHost
import Testing

@Suite(.timeLimit(.minutes(5)))
struct DeviceStoreTests {
  @Test func pairingCodeCreatesADeviceWhoseTokenAuthenticates() async throws {
    let directory = try makeTempDirectory()
    let store = DeviceStore(directory: directory, previewKeys: FixturePreviewKeys())
    let (code, _) = try await store.createPairingCode()
    #expect(code.count == DeviceStore.codeLength)
    #expect(code.allSatisfy { DeviceStore.codeAlphabet.contains($0) })

    let paired = try await store.pair(code: code, deviceName: "Jakob's iPhone")
    let device = await store.authenticate(token: paired.token)
    #expect(device?.id == paired.deviceId)
    #expect(device?.name == "Jakob's iPhone")
    #expect(await store.authenticate(token: paired.token + "x") == nil)
    #expect(await store.authenticate(token: "") == nil)
  }

  @Test func codesAreOneTimeAndAcceptDashesAndLowercase() async throws {
    let store = try DeviceStore(directory: makeTempDirectory(), previewKeys: FixturePreviewKeys())
    let (code, _) = try await store.createPairingCode()
    let typed = code.prefix(4).lowercased() + "-" + code.suffix(4)
    _ = try await store.pair(code: typed, deviceName: "Phone")
    await #expect(throws: DeviceStoreError.invalidCode) {
      _ = try await store.pair(code: code, deviceName: "Phone")
    }
  }

  @Test func codesExpireAfterTenMinutes() async throws {
    let clock = TestClock()
    let store = try DeviceStore(directory: makeTempDirectory(), previewKeys: FixturePreviewKeys(), now: { clock.now })
    let (code, expiresAt) = try await store.createPairingCode()
    #expect(expiresAt == clock.now.addingTimeInterval(600))
    clock.advance(601)
    await #expect(throws: DeviceStoreError.invalidCode) {
      _ = try await store.pair(code: code, deviceName: "Phone")
    }
  }

  @Test func repeatedWrongCodesAreThrottled() async throws {
    let store = try DeviceStore(directory: makeTempDirectory(), previewKeys: FixturePreviewKeys())
    for _ in 0 ..< DeviceStore.maxFailedAttemptsPerMinute {
      await #expect(throws: DeviceStoreError.invalidCode) {
        _ = try await store.pair(code: "WRONGONE", deviceName: "x")
      }
    }
    let (code, _) = try await store.createPairingCode()
    await #expect(throws: DeviceStoreError.tooManyAttempts) {
      _ = try await store.pair(code: code, deviceName: "x")
    }
  }

  @Test func filesAreMode0600AndHoldOnlyHashes() async throws {
    let directory = try makeTempDirectory()
    let store = DeviceStore(directory: directory, previewKeys: FixturePreviewKeys())
    let (code, _) = try await store.createPairingCode()
    let codesFile = directory.appendingPathComponent("pairing-codes.json")
    #expect(SecureFile.permissions(of: codesFile) == 0o600)
    let codeHidden = try !String(contentsOf: codesFile, encoding: .utf8).contains(code)
    #expect(codeHidden)

    let paired = try await store.pair(code: code, deviceName: "Phone")
    let devicesFile = directory.appendingPathComponent("devices.json")
    #expect(SecureFile.permissions(of: devicesFile) == 0o600)
    let contents = try String(contentsOf: devicesFile, encoding: .utf8)
    let hashedOnly = !contents.contains(paired.token) && contents.contains(DeviceStore.sha256(paired.token))
    #expect(hashedOnly)
  }

  @Test func revokeStopsTheTokenAndListShowsDevices() async throws {
    let store = try DeviceStore(directory: makeTempDirectory(), previewKeys: FixturePreviewKeys())
    let first = try await store.pair(code: store.createPairingCode().code, deviceName: "A")
    let second = try await store.pair(code: store.createPairingCode().code, deviceName: "B")
    #expect(await store.list().map(\.name) == ["A", "B"])

    #expect(try await store.revoke(id: first.deviceId))
    #expect(await store.authenticate(token: first.token) == nil)
    #expect(await store.authenticate(token: second.token)?.id == second.deviceId)
    #expect(try await !store.revoke(id: first.deviceId))
    #expect(await store.list().map(\.name) == ["B"])
  }

  @Test func aSecondStoreOnTheSameDirectorySeesChanges() async throws {
    // `tamok-host pair` and `devices revoke` run as separate processes from `serve`.
    let keys = FixturePreviewKeys()
    let directory = try makeTempDirectory()
    let cli = DeviceStore(directory: directory, previewKeys: keys)
    let server = DeviceStore(directory: directory, previewKeys: keys)
    let (code, _) = try await cli.createPairingCode()
    let paired = try await server.pair(code: code, deviceName: "Phone")
    try await cli.revoke(id: paired.deviceId)
    #expect(await server.authenticate(token: paired.token) == nil)
  }
}
