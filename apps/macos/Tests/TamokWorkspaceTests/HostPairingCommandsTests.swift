import AppKit
import Foundation
import ServiceManagement
import SwiftUI
@testable import TamokWorkspace
import Testing

/// The Terminal commands the Local Host Setup sheet offers for pairing an iPhone (TAM-129).
@Suite(.timeLimit(.minutes(5)))
struct HostPairingCommandsTests {
  private let helper =
    URL(filePath: "/Applications/Tamok Workspace.app/Contents/Helpers/TamokHost.app/Contents/MacOS/tamok-host")
  private let data = URL(filePath: "/Users/tester/Library/Application Support/com.example.workspace/Host")

  @Test func everyCommandRunsTheBundledHostWithItsOwnFolderAndTheFoundCLI() {
    let app = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
    let commands = HostPairingCommands(helper: helper, dataDirectory: data, tailscale: app)
    let host = "TAMOK_DATA_DIR='\(data.path)' TAMOK_TAILSCALE_CLI='\(app)' '\(helper.path)'"
    #expect(commands.publish == host + " serve-route publish")
    #expect(commands.remove == host + " serve-route remove")
    #expect(commands.pair(ServeRoute(host: "m.t.ts.net", port: 9443, target: 50636))
      == host + " pair --url 'https://m.t.ts.net:9443'")
    // The service's own folder is pinned, so a TAMOK_DATA_DIR left in the shell cannot redirect the code.
    let path = HostPairingCommands(helper: helper, dataDirectory: data, tailscale: nil)
    #expect(path.publish == "TAMOK_DATA_DIR='\(data.path)' '\(helper.path)' serve-route publish")
  }

  @Test func pathsWithSpacesAndQuotesSurviveTheShell() throws {
    let path = "/Users/tester/Applications/Jo's Apps/Tamok Workspace.app/Contents/Helpers/tamok-host"
    let process = Process()
    process.executableURL = URL(filePath: "/bin/sh")
    process.arguments = ["-c", "printf '%s' " + HostPairingCommands.quoted(path)]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    process.waitUntilExit()
    #expect(String(bytes: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) == path)
  }

  @Test func theCheckSaysWhichCommandToRunNextAndShowsTheEndpoint() {
    let route = ServeRoute(host: "m.t.ts.net", port: 9443, target: 50636)
    #expect(PhoneSetupCheck.missingRoute(host: "m.t.ts.net").message.contains("https://m.t.ts.net:8443 is free"))
    #expect(PhoneSetupCheck.staleRoute(route).message.contains("https://m.t.ts.net:9443"))
    #expect(PhoneSetupCheck.matching(route).message.contains("https://m.t.ts.net:9443"))
    #expect(PhoneSetupCheck.matching(route).message.contains("pair command below"))
    // A conflict names no command to run.
    #expect(!PhoneSetupCheck.conflict.message.contains("command below"))
    #expect(ServeRoute(host: "m.t.ts.net", port: 443, target: 1).url == "https://m.t.ts.net")
  }
}

/// The Local Host Setup sheet in each step of first-time setup, rendered for docs/TESTER-SETUP.md. Runs only with
/// `TAMOK_TESTER_SCREENSHOTS` set to an output folder. The service is a stand-in: nothing is registered.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TesterSetupScreenshots {
  nonisolated static let output = ProcessInfo.processInfo.environment["TAMOK_TESTER_SCREENSHOTS"]
  private let helper =
    URL(filePath: "/Applications/Tamok Workspace.app/Contents/Helpers/TamokHost.app/Contents/MacOS/tamok-host")
  private let tailscale = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
  private let host = "your-mac.your-tailnet.ts.net"

  private func setup(_ status: SMAppService.Status, port: Int? = nil) async -> HostSetup {
    let setup = HostSetup(service: HostServiceActions(
      status: { status }, register: {}, unregister: {}, conflict: { nil }, healthyPort: { port }
    ))
    await setup.refresh()
    return setup
  }

  @Test(.enabled(if: output != nil)) func renderEachStep() async throws {
    struct Step {
      let name: String
      let setup: HostSetup
      var check: PhoneSetupStatus.Result?
    }
    let steps = await [
      Step(name: "1-host-disabled", setup: setup(.notRegistered)),
      Step(name: "2-approval", setup: setup(.requiresApproval)),
      Step(name: "3-healthy", setup: setup(.enabled, port: 50636)),
      Step(name: "4-tailscale-missing", setup: setup(.enabled, port: 50636), check: .init(check: .missing)),
      Step(
        name: "5-serve-command", setup: setup(.enabled, port: 50636),
        check: .init(check: .missingRoute(host: host), tailscale: tailscale)
      ),
      Step(
        name: "6-pair-command", setup: setup(.enabled, port: 50636),
        check: .init(check: .matching(ServeRoute(host: host, port: 8443, target: 50636)), tailscale: tailscale)
      ),
      Step(name: "7-route-in-use", setup: setup(.enabled, port: 50636), check: .init(check: .conflict)),
    ]
    let directory = try URL(filePath: #require(Self.output), directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for step in steps {
      let sheet = HostSetupView(
        setup: step.setup, helper: helper,
        dataDirectory: URL(filePath: "/Users/you/Library/Application Support/com.example.workspace/Host"),
        check: step.check
      )
      .background(Color(nsColor: .windowBackgroundColor))
      .environment(\.colorScheme, .light)
      let renderer = ImageRenderer(content: sheet)
      renderer.scale = 2
      let image = try #require(renderer.cgImage)
      let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
      try png.write(to: directory.appending(path: step.name + ".png"))
    }
  }
}
