import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct VTSanitizerTests {
  let esc = "\u{1B}"

  @Test func keepsTextColoursAndCursorMovement() {
    let input = "\(esc)[1;31mred\(esc)[0m \(esc)[2J\(esc)[H\(esc)[10;5Hmoved\r\n\(esc)(B"
    #expect(VTSanitizer.sanitize(input) == input)
  }

  @Test func stripsHyperlinksButKeepsTheirText() {
    let input = "see \(esc)]8;;https://evil.example/x\(esc)\\docs\(esc)]8;;\(esc)\\ now"
    #expect(VTSanitizer.sanitize(input) == "see docs now")
  }

  @Test func stripsClipboardWritesAndTitles() {
    let input = "\(esc)]52;c;ZWNobyBwd25lZA==\u{07}a\(esc)]0;fake title\u{07}b\(esc)]2;t\(esc)\\c"
    #expect(VTSanitizer.sanitize(input) == "abc")
  }

  @Test func stripsDcsApcAndEightBitIntroducers() {
    let input = "x\(esc)P+q544e\(esc)\\y\(esc)_Gf=100;AAAA\(esc)\\z\u{9D}8;;u\u{9C}w"
    #expect(VTSanitizer.sanitize(input) == "xyzw")
  }

  @Test func stripsResizeSequences() {
    let input = "a\(esc)[8;50;200tb\(esc)[?3hc\(esc)[?1049hd\(esc)[?3;25le"
    #expect(VTSanitizer.sanitize(input) == "abc\(esc)[?1049hde")
  }

  @Test func dropsUnterminatedStringAtTheEnd() {
    #expect(VTSanitizer.sanitize("ok\(esc)]52;c;AAAA") == "ok")
  }

  @Test func plainTextDropsEverySequence() {
    let input = "\(esc)]0;t\u{07}\(esc)[1;32mok\(esc)[0m\r\n\(esc)(Bnext\(esc)[2K line\u{08}\r\nend"
    #expect(VTSanitizer.plainText(input) == "ok\nnext line\nend")
  }

  @Test func plainTextPreservesCursorForwardSpacesBetweenStyledRuns() {
    let input = "PR 3:\(esc)[1CRemote Worktree\(esc)[2CCleanup\(esc)[C(bounded\(esc)[999Ctail)"
    let expected = "PR 3: Remote Worktree  Cleanup (bounded" + String(repeating: " ", count: 16) + "tail)"
    #expect(VTSanitizer.plainText(input) == expected)
  }

  @Test func demoScreenHasNoOscLeftAfterSanitizing() {
    let session = DemoScript(now: Date()).sessions[0]
    let raw = DemoScreen.render(session, transcript: [])
    #expect(raw.contains("\(esc)]"))
    let clean = VTSanitizer.sanitize(raw)
    #expect(!clean.contains("\(esc)]"))
    #expect(clean.contains("Claude Code"))
  }
}

@Suite(.timeLimit(.minutes(5)))
struct HostEndpointTests {
  @Test func addsHttpsAndBuildsUrls() throws {
    let endpoint = try HostEndpoint(userInput: "  Mac.Tailnet.ts.net/ ")
    #expect(endpoint.baseURL.absoluteString == "https://mac.tailnet.ts.net")
    #expect(endpoint.pairURL.absoluteString == "https://mac.tailnet.ts.net/v1/pair")
    #expect(endpoint.webSocketURL.absoluteString == "wss://mac.tailnet.ts.net/v1/ws")
    #expect(endpoint.displayName == "mac.tailnet.ts.net")
  }

  @Test func allowsPlainHttpOnlyOnLoopback() throws {
    let local = try HostEndpoint(userInput: "http://127.0.0.1:7100")
    #expect(local.webSocketURL.absoluteString == "ws://127.0.0.1:7100/v1/ws")
    #expect(throws: ConnectionError.invalidHostURL) {
      try HostEndpoint(userInput: "http://mac.tailnet.ts.net")
    }
  }

  @Test func rejectsJunk() {
    for input in ["", "not a host", "ftp://mac", "https://", "https://mac?x=1", "https://u@mac"] {
      #expect(throws: ConnectionError.invalidHostURL) {
        try HostEndpoint(userInput: input)
      }
    }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PairingClientTests {
  let url = URL(filePath: "/v1/pair")

  func response(_ status: Int) -> URLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) ?? URLResponse()
  }

  @Test func decodesTheGoldenPairResponse() throws {
    let fixture = URL(filePath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "../protocol/Fixtures/pair-response.v1.json").standardized
    let data = try Data(contentsOf: fixture)
    let reply = try PairingClient.decode(data: data, response: response(200))
    #expect(!reply.token.isEmpty)
    #expect(!reply.deviceId.isEmpty)
  }

  @Test func mapsRejectedCodesAndServerErrors() {
    #expect(throws: PairingError.codeRejected) {
      try PairingClient.decode(data: Data(), response: response(401))
    }
    #expect(throws: PairingError.unexpectedResponse(500)) {
      try PairingClient.decode(data: Data(), response: response(500))
    }
    #expect(throws: PairingError.unexpectedResponse(200)) {
      try PairingClient.decode(data: Data("{}".utf8), response: response(200))
    }
  }

  @Test func refusesAnEmptyCodeWithoutCallingTheHost() async throws {
    let endpoint = try HostEndpoint(userInput: "mac.tailnet.ts.net")
    await #expect(throws: PairingError.invalidCode) {
      try await PairingClient().pair(endpoint: endpoint, code: "   ", deviceName: "iPhone")
    }
  }
}
