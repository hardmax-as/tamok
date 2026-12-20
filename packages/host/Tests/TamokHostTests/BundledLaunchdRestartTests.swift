import Foundation
@testable import TamokHost
import Testing

struct BundledLaunchdRestartTests {
  @Test func recognizesBundledWorkspaceLaunchAgentLabelForRestart() throws {
    let bundleRoot = FileManager.default.temporaryDirectory
      .appending(path: "bundled-launchd-\(UUID().uuidString)")
    let appContents = bundleRoot.appending(path: "Tamok Workspace.app/Contents")
    let helperExe = appContents.appending(path: "Helpers/TamokHost.app/Contents/MacOS/tamok-host")
    try FileManager.default.createDirectory(
      at: helperExe.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: bundleRoot) }

    let plist = try PropertyListSerialization.data(
      fromPropertyList: ["CFBundleIdentifier": "com.hardmax.tamok.workspace"],
      format: .xml,
      options: 0
    )
    try plist.write(to: appContents.appending(path: "Info.plist"))

    #expect(SourceRegistration.runsUnderLaunchd(
      environment: ["XPC_SERVICE_NAME": "com.hardmax.tamok.workspace.host-agent"],
      executable: helperExe
    ))
    #expect(SourceRegistration.runsUnderLaunchd(
      environment: ["XPC_SERVICE_NAME": "com.hardmax.tamok-host"],
      executable: helperExe
    ))
    #expect(!SourceRegistration.runsUnderLaunchd(
      environment: ["XPC_SERVICE_NAME": "com.other.app.host-agent"],
      executable: helperExe
    ))
    #expect(!SourceRegistration.runsUnderLaunchd(
      environment: [:],
      executable: helperExe
    ))
  }
}
