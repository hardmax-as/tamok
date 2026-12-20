import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)), .serialized)
struct BetaReviewSnapshotTests {
  enum Phone: String, CaseIterable, Sendable {
    case se, proMax

    var width: CGFloat {
      self == .se ? 375 : 440
    }

    var height: CGFloat {
      self == .se ? 667 : 956
    }
  }

  static let permission = PermissionRequest(
    id: "test-suite", kind: .toolUse, tool: "Bash", summary: "Run the complete checkout test suite",
    detail: "npm test -- --watch=false --runInBand", evidenceComplete: true, askedAt: Date(timeIntervalSince1970: 0)
  )

  @Test(arguments: Phone.allCases)
  func approval(phone: Phone) {
    TamokSnapshot.assert(
      ApprovalBanner(
        permission: Self.permission, agent: "claude", answerable: true, canAnswer: true,
        allow: { _ in }, deny: {}, open: {}
      )
      .padding(.horizontal, 16),
      named: "banner-\(phone.rawValue)", appearance: .light, size: .accessibility3,
      width: phone.width, height: 260
    )
    TamokSnapshot.assert(
      ApprovalReview(permission: Self.permission, canAnswer: true, allow: {}),
      named: "command-\(phone.rawValue)", appearance: .light, size: .accessibility3,
      width: phone.width, height: phone.height
    )
  }

  @Test(arguments: Phone.allCases)
  func welcome(phone: Phone) {
    let model = AppModel(
      credentialStore: InMemoryCredentialStore(), hostStore: InMemoryHostRecordStore(),
      pushKeys: InMemoryPushPreviewKeyStore()
    )
    TamokSnapshot.assert(
      OnboardingView(start: .welcome, usesDemoHost: false)
        .environment(model).environment(PushCoordinator())
        .environment(\._accessibilityReduceMotion, true),
      named: phone.rawValue, appearance: .light, size: .accessibility3, width: phone.width, height: phone.height
    )
  }

  @Test(arguments: Phone.allCases)
  func busySession(phone: Phone) {
    var session = SessionSummary(
      id: "parser", title: "Refactor the config parser", agent: "codex", source: "zmx", cwd: "/demo/api",
      state: .working, statusSource: .heuristic, updatedAt: Date(timeIntervalSince1970: 0)
    )
    session.inboxRow = InboxRow(pullRequest: PullRequestBadge(number: 134, state: .open))
    session.subagents = ["tests", "docs"].map { SubagentSummary(id: $0, title: $0, status: .running) }
    TamokSnapshot.assert(
      SessionRow(session: session, activityTime: "now", isPinned: false, hostName: "MacBook Pro", connection: nil)
        .padding(.horizontal, 16),
      named: phone.rawValue, appearance: .light, size: .accessibility3, width: phone.width, height: 510
    )
  }

  @Test(arguments: Phone.allCases)
  func voice(phone: Phone) {
    let voice = VoiceModel(
      detail: ComposerSnapshotTests.model(.empty), audio: TestVoiceAudio(), language: .norwegian, readAloud: false
    )
    for draft in ["", "Demo draft"] {
      voice.detail.draft = draft
      TamokSnapshot.assert(
        VoiceControls(voice: voice, close: {}),
        named: "\(phone.rawValue)-\(draft.isEmpty ? "empty" : "draft")", appearance: .light,
        width: phone.width, height: phone.height
      )
    }
  }

  @Test(arguments: Phone.allCases, TamokSnapshot.Appearance.allCases)
  func terminalVoice(phone: Phone, appearance: TamokSnapshot.Appearance) {
    let model = ComposerSnapshotTests.model(.empty)
    model.mode = .terminal
    TamokSnapshot.assert(
      ComposerView(model: model, openVoice: {}).padding(.horizontal, 12).background(Color.black),
      named: "\(phone.rawValue)-\(appearance.rawValue)", appearance: appearance, width: phone.width, height: 90
    )
  }
}
