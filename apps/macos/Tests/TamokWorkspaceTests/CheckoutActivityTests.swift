import AppKit
import Foundation
import SwiftUI
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// The sidebar's idle "zzz" and unseen-activity dot (TAM-197).
@Suite(.timeLimit(.minutes(5)))
struct CheckoutActivityTests {
  private static let seen = Date(timeIntervalSince1970: 1_800_000_000)

  private func session(
    _ state: SessionState, updated: TimeInterval = -60, message: TimeInterval? = nil
  ) -> SessionSummary {
    var session = SessionSummary(
      id: UUID().uuidString, title: "agent", agent: "claude", source: "hook", cwd: "/dev/app", state: state,
      statusSource: .hook, updatedAt: Self.seen.addingTimeInterval(updated)
    )
    if let message {
      session.inboxRow = InboxRow(lastActivityAt: Self.seen.addingTimeInterval(message))
    }
    return session
  }

  @Test func idleOnlyWhileEveryAgentInTheCheckoutIsIdleOrDone() {
    #expect(CheckoutActivity(sessions: [session(.idle)], seen: Self.seen).idle)
    #expect(CheckoutActivity(sessions: [session(.idle), session(.done)], seen: Self.seen).idle)
    #expect(!CheckoutActivity(sessions: [], seen: Self.seen).idle)
    #expect(!CheckoutActivity(sessions: [session(.idle), session(.working)], seen: Self.seen).idle)
    #expect(!CheckoutActivity(sessions: [session(.needsYou(reason: .permission))], seen: Self.seen).idle)
    #expect(!CheckoutActivity(sessions: [session(.failed)], seen: Self.seen).idle)
    #expect(!CheckoutActivity(sessions: [session(.unknown)], seen: Self.seen).idle)
  }

  @Test func theDotShowsForActivitySinceTheRowWasLastOpenAndNotWhileItIsOpen() {
    // A turn that finished after the row was left.
    let finished = CheckoutActivity(sessions: [session(.idle, message: 30)], seen: Self.seen)
    #expect(finished == CheckoutActivity(idle: true, unseen: .activity))
    // Nothing new since then: idle, no dot.
    #expect(CheckoutActivity(sessions: [session(.idle, message: -30)], seen: Self.seen).unseen == nil)
    // A working agent's new output shows the dot without "zzz".
    #expect(CheckoutActivity(sessions: [session(.working, message: 5)], seen: Self.seen)
      == CheckoutActivity(idle: false, unseen: .activity))
    // A state change alone, with no message, is not activity.
    #expect(CheckoutActivity(sessions: [session(.done, updated: 30)], seen: Self.seen).unseen == nil)
    // While the row is open in the main area there is nothing unseen.
    #expect(CheckoutActivity(sessions: [session(.idle, message: 30)], seen: nil).unseen == nil)
  }

  @Test func waitingForTheUserIsEmberAndWinsOverOtherActivity() {
    let waiting = session(.needsYou(reason: .question), updated: 10)
    let activity = CheckoutActivity(sessions: [session(.idle, message: 20), waiting], seen: Self.seen)
    #expect(activity == CheckoutActivity(idle: false, unseen: .needsYou))
    // An agent that was already waiting when the row was last open no longer lights the dot.
    #expect(CheckoutActivity(sessions: [session(.needsYou(reason: .permission), updated: -10)], seen: Self.seen)
      .unseen == nil)
    #expect(CheckoutActivity.Unseen.needsYou.color == CheckoutActivity.ember)
    #expect(CheckoutActivity.Unseen.activity.color != CheckoutActivity.ember)
  }

  @Test func aPlainShellIsNotAnIdleAgentAndAnAgentInASubfolderKeepsItsDot() {
    func summary(_ agent: String, cwd: String, _ state: SessionState, updated: TimeInterval = 10) -> SessionSummary {
      SessionSummary(
        id: UUID().uuidString, title: agent, agent: agent, source: "tmux", cwd: cwd, state: state,
        statusSource: .heuristic, updatedAt: Self.seen.addingTimeInterval(updated)
      )
    }
    // The main checkout, a linked worktree beside it and one inside it, and a folder whose name only starts the same.
    let checkouts: Set = ["/dev/app", "/dev/app-worktrees/live", "/dev/app/.worktrees/fix", "/dev/app-feature"]
    let shell = summary("shell", cwd: "/dev/app", .idle)
    #expect(CheckoutActivity.sessions([shell], for: "/dev/app", among: checkouts).isEmpty)
    #expect(!CheckoutActivity(
      sessions: CheckoutActivity.sessions([shell], for: "/dev/app", among: checkouts),
      seen: Self.seen
    ).idle)

    let waiting = summary("claude", cwd: "/dev/app/packages/host", .needsYou(reason: .permission))
    let mine = CheckoutActivity.sessions([shell, waiting], for: "/dev/app", among: checkouts)
    #expect(mine.map(\.id) == [waiting.id])
    #expect(CheckoutActivity(sessions: mine, seen: Self.seen) == CheckoutActivity(unseen: .needsYou))

    let nested = summary("codex", cwd: "/dev/app/.worktrees/fix/src", .needsYou(reason: .question))
    let linked = summary("claude", cwd: "/dev/app-worktrees/live", .idle)
    let sibling = summary("claude", cwd: "/dev/app-feature/docs", .working)
    let all = [shell, waiting, nested, linked, sibling]
    #expect(CheckoutActivity.sessions(all, for: "/dev/app", among: checkouts).map(\.id) == [waiting.id])
    #expect(CheckoutActivity.sessions(all, for: "/dev/app/.worktrees/fix", among: checkouts).map(\.id) == [nested.id])
    #expect(CheckoutActivity.sessions(all, for: "/dev/app-worktrees/live", among: checkouts).map(\.id) == [linked.id])
    #expect(CheckoutActivity.sessions(all, for: "/dev/app-feature", among: checkouts).map(\.id) == [sibling.id])
    #expect(CheckoutActivity.owner(of: "/dev/elsewhere", among: checkouts) == nil)
  }

  @Test func voiceOverReadsIdleAndNewActivity() {
    let row = WorktreeRow(path: "/dev/app-feat", branch: "feat/live", isDefault: false, title: "live")
    let both = WorktreeRowStatus(activity: CheckoutActivity(idle: true, unseen: .activity))
    let label = both.accessibilityLabel(for: row)
    #expect(label.hasSuffix(", idle, new activity"))
    let waiting = WorktreeRowStatus(activity: CheckoutActivity(unseen: .needsYou)).accessibilityLabel(for: row)
    #expect(waiting.hasSuffix(", needs you, not seen"))
    #expect(!WorktreeRowStatus().accessibilityLabel(for: row).contains("idle"))
  }

  @Test func leavingAFolderStartsItsUnseenTimeAndOpeningItClearsIt() throws {
    var contexts = WorkspaceContexts()
    // Never left since the Workspace started: activity from the start counts.
    #expect(contexts.seen("/dev/app") == contexts.startedAt)
    contexts.path = "/dev/app"
    #expect(contexts.seen("/dev/app") == nil)
    let before = Date()
    contexts.path = "/dev/other"
    let left = try #require(contexts.seen("/dev/app"))
    #expect(left >= before && left <= Date())
    #expect(contexts.seen("/dev/other") == nil)
    // The paired readers leave a folder too.
    contexts.path = nil
    #expect(try #require(contexts.seen("/dev/other")) >= left)
    let restored = try #require(WorkspaceContexts.read(JSONEncoder().encode(contexts)))
    #expect(restored.leftAt.isEmpty)
  }

  @Test @MainActor func theDotIsNeutralUnlessAnAgentNeedsYou() throws {
    func centre(_ unseen: CheckoutActivity.Unseen) throws -> NSColor {
      let renderer = ImageRenderer(content: UnseenDot(unseen: unseen).environment(\.colorScheme, .dark))
      renderer.scale = 4
      let image = try #require(renderer.cgImage)
      let bitmap = NSBitmapImageRep(cgImage: image)
      return try #require(bitmap.colorAt(x: image.width / 2, y: image.height / 2)?.usingColorSpace(.sRGB))
    }
    let activity = try centre(.activity)
    #expect(abs(activity.redComponent - activity.greenComponent) < 0.04)
    #expect(abs(activity.greenComponent - activity.blueComponent) < 0.04 && activity.redComponent > 0.7)
    let waiting = try centre(.needsYou)
    #expect(waiting.redComponent - waiting.blueComponent > 0.5)
  }
}
