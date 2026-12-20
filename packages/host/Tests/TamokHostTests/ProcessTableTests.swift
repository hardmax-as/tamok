@testable import TamokHost
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ProcessTableTests {
  /// Shape of a real snapshot: zmx daemon → root-owned login → shell → agent.
  let sample = """
    1     0 /sbin/launchd
  501     1 /Applications/supacode.app/Contents/Resources/zmx/zmx attach supa-abc
  502   501 /usr/bin/login -flp example /bin/zsh
  503   502 -zsh
  504   503 node /usr/local/bin/claude
  garbage line
  """

  @Test func findsTheAgentUnderAZmxSession() {
    let table = ProcessTable(psOutput: sample)
    let chain = table.descendants(of: 501).map(\.command)
    #expect(chain == ["/usr/bin/login -flp example /bin/zsh", "-zsh", "node /usr/local/bin/claude"])
  }

  @Test func skipsMalformedLinesAndCapsCommands() {
    let table = ProcessTable(
      psOutput: "  7 1 " + String(repeating: "x", count: 10) + "\nnot a line",
      maxCommandLength: 4
    )
    #expect(table.entries.count == 1)
    #expect(table.entries[7]?.command == "xxxx")
  }
}
