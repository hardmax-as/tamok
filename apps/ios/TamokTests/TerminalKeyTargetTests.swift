import Foundation
@testable import Tamok
import TamokProtocol
import Testing

extension SessionViewModelTests {
  @Test func eachExplicitTerminalTapUsesTheSheetSession() async throws {
    let h = make()
    h.model.openKeys()
    let target = try #require(h.model.keySheet)
    h.model.toggleCtrl()
    #expect(h.client.calls.isEmpty)
    await h.model.sendControl("a", to: target)
    for key in [TerminalKey.escape, .tab, .left, .up, .right, .down] {
      await h.model.sendKey(key, to: target)
    }
    await h.model.paste(["one", "two"], to: target)
    #expect(h.client.calls == [
      .key(.ctrlA, "s1"), .key(.escape, "s1"), .key(.tab, "s1"), .key(.left, "s1"),
      .key(.up, "s1"), .key(.right, "s1"), .key(.down, "s1"), .paste("one\ntwo", "s1"),
    ])
  }

  @Test func aPermissionRequestSuspendsAnAlreadyOpenTerminalKeyboard() async throws {
    let h = make()
    h.model.openKeys()
    let target = try #require(h.model.keySheet)
    var row = try #require(h.model.session)
    row.pendingPermission = PermissionRequest(
      id: "new",
      kind: .toolUse,
      tool: "Edit",
      summary: "Review edit",
      detail: "File content",
      askedAt: .now
    )
    h.store.apply(.sessionUpdated(seq: 2, session: row))
    await h.model.sendKey(.enter, to: target)
    await h.model.paste(["y"], to: target)
    #expect(h.model.currentKeyTarget == nil && h.client.calls.isEmpty)
  }

  @Test func hostOfferWithdrawalDisablesKeysWithoutARequestCard() async throws {
    let h = make()
    h.model.openKeys()
    let target = try #require(h.model.keySheet)
    var row = try #require(h.model.session)
    row.state = .needsYou(reason: .permission)
    h.store.apply(.sessionUpdated(seq: 2, session: row))
    await h.model.sendKey(.enter, to: target)
    #expect(h.model.currentKeyTarget == nil)
    row.state = .idle
    row.keyboardRevision = UUID()
    h.store.apply(.sessionUpdated(seq: 3, session: row))
    await h.model.paste(["old"], to: target)
    #expect(h.client.calls.isEmpty)
  }

  @Test func staleSheetCannotSendAKeyControlOrPaste() async throws {
    let h = make()
    h.model.openKeys()
    let target = try #require(h.model.keySheet)
    var replacement = try #require(h.model.session)
    replacement.terminalInstance = UUID()
    h.store.apply(.sessionUpdated(seq: 2, session: replacement))
    h.model.toggleCtrl()
    await h.model.sendControl("a", to: target)
    await h.model.sendKey(.enter, to: target)
    await h.model.paste(["stale"], to: target)
    #expect(h.client.calls.isEmpty)
    h.model.openKeys()
    let fresh = try #require(h.model.keySheet)
    #expect(fresh != target && !h.model.ctrlLatched)
    h.store.setConnection(.live, liveID: UUID())
    await h.model.sendKey(.tab, to: fresh)
    await h.model.paste(["old connection"], to: fresh)
    #expect(h.client.calls.isEmpty)
  }
}
