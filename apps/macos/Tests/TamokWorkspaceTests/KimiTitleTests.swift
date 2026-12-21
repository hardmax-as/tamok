import Darwin
import Foundation
import TamokClient
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct KimiTitleTests {
  /// Kimi Code replaces its argv with the title `kimi-code` once it has started.
  @Test func classifiesKimiBeforeAndAfterItRenamesItself() {
    func agent(_ path: String, _ arguments: [String]?) -> AgentIdentity.Mark? {
      LocalTitleProcess.classify(executablePath: path, arguments: arguments).agent
    }
    #expect(agent("/Users/me/.kimi-code/bin/kimi", ["kimi", "--continue"]) == .kimi)
    #expect(agent("/Users/me/.kimi-code/bin/kimi", ["kimi-code", ""]) == .kimi)
    #expect(agent("/opt/homebrew/bin/node", ["node", "/opt/homebrew/bin/kimi", "-m", "web"]) == .kimi)
    #expect(agent("/opt/homebrew/bin/node", ["kimi-code", "", ""]) == .kimi)
    for arguments in [["kimi", "web"], ["kimi", "acp"], ["kimi", "-p", "hi"], ["kimi", "--version"]] {
      #expect(agent("/Users/me/.kimi-code/bin/kimi", arguments) == nil, "\(arguments)")
    }
    #expect(LocalConversationTitle.fallbackLabel(for: .kimi) == "Kimi")
    #expect(LocalConversationTitle.clean("Kimi Code") == nil)
  }

  /// `kimi web` has the same title as the TUI, but leaves its terminal in line mode.
  @Test func onlyARawTerminalShowsTheTUI() {
    var primary: Int32 = -1
    var replica: Int32 = -1
    #expect(openpty(&primary, &replica, nil, nil, nil) == 0)
    defer {
      close(primary)
      close(replica)
    }
    var file = stat()
    var mode = termios()
    #expect(fstat(replica, &file) == 0 && tcgetattr(replica, &mode) == 0)
    #expect(!LocalTitleProcess.isRawTerminal(file.st_rdev))
    cfmakeraw(&mode)
    #expect(tcsetattr(replica, TCSANOW, &mode) == 0)
    #expect(LocalTitleProcess.isRawTerminal(file.st_rdev))
  }
}
