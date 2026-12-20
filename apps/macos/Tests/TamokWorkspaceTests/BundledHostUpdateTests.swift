import Foundation
import Sparkle
@testable import TamokWorkspace
import Testing

/// After an in-app update the host job restarts once, so it runs the helper the new app carries (TAM-153).
@Suite(.timeLimit(.minutes(5)))
struct BundledHostUpdateTests {
  @Test func onlyAHostStartedBeforeTheHelperWasWrittenIsOutdated() throws {
    let app = FileManager.default.temporaryDirectory.appending(path: "update-\(UUID().uuidString).app")
    defer { try? FileManager.default.removeItem(at: app) }
    let installation = BundledHostInstallation(
      app: app, home: FileManager.default.temporaryDirectory, identifier: "local.tamok.update-test"
    )
    try FileManager.default.createDirectory(
      at: installation.helper.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try Data("#!/bin/sh\n".utf8).write(to: installation.helper)
    // An archive keeps the helper's creation date from the build; unpacking it sets only the status-change time.
    try FileManager.default.setAttributes([.creationDate: Date.distantPast], ofItemAtPath: installation.helper.path)
    let written = try #require(
      installation.helper.resourceValues(forKeys: [.attributeModificationDateKey]).attributeModificationDate
    )
    let job = Data("gui/501/local.tamok.update-test.host-agent = {\n\tpid = 4242\n}\n".utf8)

    #expect(installation.runsOlderHelper(jobInfo: job) { $0 == 4242 ? written.addingTimeInterval(-60) : nil })
    #expect(!installation.runsOlderHelper(jobInfo: job) { _ in written.addingTimeInterval(60) })
    // No loaded job, no running process, or an unreadable start: nothing to restart.
    #expect(!installation.runsOlderHelper(jobInfo: nil) { _ in .distantPast })
    #expect(!installation.runsOlderHelper(jobInfo: Data("{\n\tstate = waiting\n}\n".utf8)) { _ in .distantPast })
    #expect(!installation.runsOlderHelper(jobInfo: job) { _ in nil })
    #expect(installation.label == "local.tamok.update-test.host-agent")
  }

  private var macPackage: URL {
    URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }

  @Test func packagedUpdateSettingsDefaultToChecksOnly() throws {
    let data = try Data(contentsOf: macPackage.appending(path: "Info.plist"))
    let plist = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    #expect(plist["SUEnableAutomaticChecks"] as? Bool == true)
    // Every four hours instead of Sparkle's daily default, so a fix reaches people who never quit the app.
    #expect(plist["SUScheduledCheckInterval"] as? Int == 4 * 60 * 60)
    #expect(plist["SUAutomaticallyUpdate"] as? Bool == false)
    #expect(plist["SUEnableSystemProfiling"] as? Bool == false)
    #expect(plist["SUFeedURL"] as? String == "https://tamok-notify.hardmax.no/v1/appcast.xml")
    #expect(plist["SUPublicEDKey"] as? String == "")
    #expect(!WorkspaceUpdates.isConfigured(plist))
  }

  @Test func emptySigningKeySkipsUpdaterStartup() {
    let info = ["SUFeedURL": "https://updates.example/appcast.xml", "SUPublicEDKey": ""]
    #expect(WorkspaceUpdates(info: info) == nil)
  }

  @Test func standardDriverCanDeliverAndClearQuietReminders() {
    let notice = WorkspaceUpdateNotice()
    #expect(notice.supportsGentleScheduledUpdateReminders)
    #expect(notice.version == nil)
    for selector in [
      #selector(SPUStandardUserDriverDelegate.standardUserDriverShouldHandleShowingScheduledUpdate(
        _:andInImmediateFocus:
      )),
      #selector(SPUStandardUserDriverDelegate.standardUserDriverWillHandleShowingUpdate(_:forUpdate:state:)),
      NSSelectorFromString("standardUserDriverDidReceiveUserAttentionForUpdate:"),
      #selector(SPUStandardUserDriverDelegate.standardUserDriverWillFinishUpdateSession),
    ] {
      #expect(notice.responds(to: selector))
    }
  }

  @Test(arguments: ["", "invalid", "AQI="])
  func releaseBuildRejectsMissingOrMalformedKeyBeforeCompiling(key: String) throws {
    let output = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".dmg")
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/python3")
    process.arguments = [
      macPackage.appending(path: "Distribution/build-dmg").path, "--release", "--bundle-id", "example.workspace",
      "--version", "2", output.path,
    ]
    process.environment = ["TAMOK_UPDATE_PUBLIC_KEY": key, "PATH": ""]
    let errors = ProcessLaunch.pipe()
    process.standardError = errors
    try process.run()
    let message = try #require(String(bytes: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8))
    process.waitUntilExit()
    #expect(process.terminationStatus == 2)
    #expect(message.contains("SUPublicEDKey"))
    #expect(!FileManager.default.fileExists(atPath: output.path))
  }

  /// Only a build with a downloadable feed and a 32-byte Ed25519 key starts the updater.
  @Test func updatesNeedAFeedAndItsKey() {
    let key = Data(repeating: 7, count: 32).base64EncodedString()
    let feed = "https://updates.example/appcast.xml"
    #expect(WorkspaceUpdates.isConfigured(["SUFeedURL": feed, "SUPublicEDKey": key]))
    #expect(WorkspaceUpdates.isConfigured(["SUFeedURL": "http://127.0.0.1:8123/appcast.xml", "SUPublicEDKey": key]))
    #expect(!WorkspaceUpdates.isConfigured([:]))
    #expect(!WorkspaceUpdates.isConfigured(["SUFeedURL": feed]))
    #expect(!WorkspaceUpdates.isConfigured(["SUFeedURL": "file:///tmp/appcast.xml", "SUPublicEDKey": key]))
    let short = Data(repeating: 7, count: 16).base64EncodedString()
    #expect(!WorkspaceUpdates.isConfigured(["SUFeedURL": feed, "SUPublicEDKey": short]))
  }
}
