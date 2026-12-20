import Foundation
import TamokProtocol
import Testing

/// The text onboarding (TAM-50) shows for tools that need the user to opt in before Tamok can see them.
@Suite(.timeLimit(.minutes(5)))
struct SourceSetupGuideTests {
  @Test func everyOptInToolHasAGuideWithSteps() {
    #expect(SourceSetupGuide.all.map(\.sourceId) == ["kitty", "cmux"])
    for guide in SourceSetupGuide.all {
      #expect(!guide.title.isEmpty && !guide.why.isEmpty && !guide.steps.isEmpty && !guide.privacy.isEmpty)
      #expect(SourceSetupGuide.guide(for: guide.sourceId) == guide)
    }
    #expect(SourceSetupGuide.guide(for: "tmux") == nil)
  }

  /// The kitty lines were checked against kitty 0.51.1: with them in kitty.conf kitty opens
  /// `/tmp/kitty-<pid>`, and Tamok's detection finds it without any path setting.
  @Test func kittyNamesTheExactConfigLines() {
    let config = SourceSetupGuide.kitty.configLines.joined(separator: "\n")
    #expect(config == "allow_remote_control socket-only\nlisten_on unix:/tmp/kitty-{kitty_pid}")
  }

  /// cmux 0.65.2's Settings labels: Automation > Socket Control Mode > Automation mode.
  @Test func cmuxNamesTheSettingAsTheAppShowsIt() {
    let steps = SourceSetupGuide.cmux.steps.joined(separator: " ")
    #expect(steps.contains("Socket Control Mode") && steps.contains("Automation mode"))
    #expect(SourceSetupGuide.cmux.configLines == [#""automation": { "socketControlMode": "automation" }"#])
  }
}
