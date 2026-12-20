import Foundation
@testable import TamokProtocol
import Testing

/// Verified Njunis installation frames, manifest validation, and `/healthz` decoding (TAM-152).
@Suite(.timeLimit(.minutes(5)))
struct NjunisInstallFixtureTests {
  static let sampleDate = GoldenFixtureTests.sampleDate

  static let clientFrames: [ClientFrame] = [
    .readNjunisInstallStatus(requestId: "req-n1"),
    .installNjunis(requestId: "req-n2"),
  ]

  static let serverFrame = ServerFrame.njunisInstallProgress(NjunisInstallProgress(
    phase: .awaitingSetup,
    appInstalled: true,
    daemonReachable: false,
    claudeHooksInstalled: false,
    integrationEnabled: false,
    version: "1.5.0",
    message: "Confirm capture setup in the Njunis window on your Mac.",
    updatedAt: sampleDate
  ))

  @Test func clientFramesMatchGoldenFile() throws {
    try assertGolden(Self.clientFrames, file: "client-njunis-install.v1.json")
  }

  @Test func serverFrameMatchesGoldenFile() throws {
    try assertGolden(Self.serverFrame, file: "server-njunis-install.v1.json")
    #expect(Self.serverFrame.seq == nil)
  }

  @Test func unknownProgressPhaseAndHookStateDecodeGracefully() throws {
    let json = """
    {
      "phase": "futurePhase",
      "appInstalled": true,
      "daemonReachable": false,
      "claudeHooksInstalled": false,
      "integrationEnabled": false,
      "updatedAt": "2026-11-27T16:00:00Z"
    }
    """
    let progress = try WireCoding.decoder().decode(NjunisInstallProgress.self, from: Data(json.utf8))
    #expect(progress.phase == .unknown)

    let healthzJSON = """
    {
      "apiVersion": 1,
      "version": "1.6.0",
      "capture": {
        "claudeHooks": "brandNewState",
        "codex": true
      }
    }
    """
    let healthz = try JSONDecoder().decode(NjunisHealthzResponse.self, from: Data(healthzJSON.utf8))
    #expect(healthz.capture?.claudeHooks == .unknown)
    #expect(!healthz.isClaudeCaptureInstalled)
  }

  @Test func realShapedHealthzConfirmsClaudeHooksAndTreatsLegacyAsUnconfirmed() throws {
    let liveJSON = """
    {
      "apiVersion": 1,
      "capture": {
        "claudeHooks": "installed",
        "codex": true,
        "cursorHooks": "absent",
        "antigravity": true
      },
      "version": "1.5.0",
      "extraField": 123
    }
    """
    let live = try JSONDecoder().decode(NjunisHealthzResponse.self, from: Data(liveJSON.utf8))
    #expect(live.apiVersion == 1)
    #expect(live.version == "1.5.0")
    #expect(live.isClaudeCaptureInstalled)

    let legacyJSON = #"{"apiVersion": 1, "version": "1.3.0"}"#
    let legacy = try JSONDecoder().decode(NjunisHealthzResponse.self, from: Data(legacyJSON.utf8))
    #expect(!legacy.isClaudeCaptureInstalled)
  }

  @Test func manifestValidationAcceptsValidManifestAndAllowsExtraFields() throws {
    let json = """
    {
      "schema": 1,
      "version": "1.5.0",
      "channel": "stable",
      "platform": "macos",
      "arch": "arm64",
      "url": "https://releases.njunis.app/Njunis-1.5.0-arm64.dmg",
      "size": 50057556,
      "sha256": "eb4b322092c4860b1979540afab189edc713b1477d56a369b13abba637f1e9c8",
      "minimumSystemVersion": "14.8.7",
      "teamId": "QS22KUQ4QT",
      "publishedAt": "2026-12-13T14:19:24.393Z",
      "futureMetadata": "ignored"
    }
    """
    let manifest = try JSONDecoder().decode(NjunisReleaseManifest.self, from: Data(json.utf8))
    let url = try manifest.validate(currentOSVersion: "26.0.0", architecture: "arm64")
    #expect(url.absoluteString == "https://releases.njunis.app/Njunis-1.5.0-arm64.dmg")
    #expect(NjunisReleaseManifest.isOSVersion("14.8.7", atLeast: "14.8.7"))
    #expect(NjunisReleaseManifest.isOSVersion("15.0", atLeast: "14.8.7"))
    #expect(!NjunisReleaseManifest.isOSVersion("14.8.6", atLeast: "14.8.7"))
  }

  static let validManifest = NjunisReleaseManifest(
    schema: 1,
    version: "1.5.0",
    channel: "stable",
    platform: "macos",
    arch: "arm64",
    url: "https://releases.njunis.app/Njunis-1.5.0-arm64.dmg",
    size: 50_057_556,
    sha256: "eb4b322092c4860b1979540afab189edc713b1477d56a369b13abba637f1e9c8",
    minimumSystemVersion: "14.8.7",
    teamId: "QS22KUQ4QT",
    publishedAt: "2026-12-13T14:19:24.393Z"
  )

  @Test func manifestValidationRejectsIncompatibleEnvironment() {
    var badSchema = Self.validManifest
    badSchema.schema = 2
    #expect(throws: NjunisReleaseManifest.ValidationError.unsupportedSchema(2)) {
      _ = try badSchema.validate(currentOSVersion: "26.0.0", architecture: "arm64")
    }
    let badArch = NjunisReleaseManifest.ValidationError.unsupportedArchitecture(expected: "arm64", actual: "x86_64")
    #expect(throws: badArch) {
      _ = try Self.validManifest.validate(currentOSVersion: "26.0.0", architecture: "x86_64")
    }
    let oldOS = NjunisReleaseManifest.ValidationError.unsupportedOSVersion(required: "14.8.7", current: "14.8.6")
    #expect(throws: oldOS) {
      _ = try Self.validManifest.validate(currentOSVersion: "14.8.6", architecture: "arm64")
    }
  }

  @Test func manifestValidationRejectsUntrustedOriginTeamHashOrSize() {
    var badTeam = Self.validManifest
    badTeam.teamId = "EVILTEAM01"
    #expect(throws: NjunisReleaseManifest.ValidationError.untrustedTeam("EVILTEAM01")) {
      _ = try badTeam.validate(currentOSVersion: "26.0.0", architecture: "arm64")
    }
    for badURL in [
      "http://releases.njunis.app/Njunis-1.5.0-arm64.dmg",
      "https://evil.example/Njunis-1.5.0-arm64.dmg",
      "https://releases.njunis.app/../evil.dmg",
      "https://releases.njunis.app/Njunis-1.5.0-arm64.pkg",
      "https://releases.njunis.app/Njunis-1.5.0-arm64.dmg?redirect=evil",
    ] {
      var manifest = Self.validManifest
      manifest.url = badURL
      #expect(throws: NjunisReleaseManifest.ValidationError.untrustedURL(badURL)) {
        _ = try manifest.validate(currentOSVersion: "26.0.0", architecture: "arm64")
      }
    }
    var badHash = Self.validManifest
    badHash.sha256 = "not-a-hash"
    #expect(throws: NjunisReleaseManifest.ValidationError.invalidSHA256) {
      _ = try badHash.validate(currentOSVersion: "26.0.0", architecture: "arm64")
    }
    var huge = Self.validManifest
    huge.size = NjunisInstallConstants.maxArchiveBytes + 1
    #expect(throws: NjunisReleaseManifest.ValidationError.invalidSize(huge.size)) {
      _ = try huge.validate(currentOSVersion: "26.0.0", architecture: "arm64")
    }
  }

  private func assertGolden<T: Codable & Equatable>(_ value: T, file: String) throws {
    let url = GoldenFixtureTests.fixtures.appending(path: file)
    let encoded = try WireCoding.encoder().encode(value)
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_FIXTURES"] == "1" {
      try encoded.write(to: url)
    }
    let golden = try Data(contentsOf: url)
    #expect(try WireCoding.decoder().decode(T.self, from: golden) == value)
    #expect(encoded == golden, "Encoded frame differs from \(file); re-record only for a deliberate protocol change")
  }
}
