import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite("Screen Tour macOS Findings")
struct ScreenTourMacFindingsTests {
  @Test("English formatting avoids Norwegian commas and spaces in byte counts and dates")
  func englishLocaleFormatting() {
    let formatted = WorktreeStorageFormatter.bytes(2_370_000_000)
    #expect(!formatted.contains(","))
    #expect(formatted.contains("GB"))

    let date = Date(timeIntervalSince1970: 1_797_249_600) // Dec 2026
    let dateText = WorkspaceLocale.abbreviatedDateTime(date)
    #expect(!dateText.contains("des."))
  }

  @Test("Agent display names are capitalized and Gemini naming is unified across CLI tools")
  func agentDisplayNamesAndUnifiedGemini() {
    #expect(StartAgent.claude.displayName == "Claude Code")
    #expect(StartAgent.codex.displayName == "Codex")
    #expect(StartAgent.opencode.displayName == "OpenCode")
    #expect(StartAgent.pi.displayName == "Pi")
    #expect(CLIToolID.agy.displayName == "Gemini (Antigravity)")
  }

  @Test("Remote listening ports show the remote host name instead of localhost")
  func remoteListeningPortDisplay() {
    let key = HostSessionKey(hostId: "build-box", sessionId: "s1")
    let localPort = WorkspaceDetectedPort(
      id: "local-5173",
      port: ListeningPort(port: 5173, host: "127.0.0.1", processName: "vite"),
      sessionKey: key,
      sessionTitle: "dev",
      hostName: "studio-mac",
      isLocal: true
    )
    let remotePort = WorkspaceDetectedPort(
      id: "remote-8080",
      port: ListeningPort(port: 8080, host: "0.0.0.0", processName: "node"),
      sessionKey: key,
      sessionTitle: "api",
      hostName: "build-box",
      isLocal: false
    )
    #expect(localPort.displayHostPort == "localhost:5173")
    #expect(localPort.copyableAddress == "http://127.0.0.1:5173")
    #expect(remotePort.displayHostPort == "build-box:8080")
    #expect(remotePort.copyableAddress == "build-box:8080")
  }

  @Test("Broadcast compactAddress strips embedded HTTPS endpoint URLs")
  func broadcastCompactAddressStripsEndpointURL() {
    let compact = WorkspaceBroadcastRecipient.compactAddress(
      hostName: "build-box (https://build-box.example-tailnet.ts.net:8443)",
      sessionId: "codex-1"
    )
    #expect(compact == "build-box · codex-1")
    #expect(!compact.contains("https://"))
    #expect(WorkspaceBroadcastRecipient.compactAddress(hostName: "studio-mac", sessionId: "s2") == "studio-mac · s2")
  }
}
