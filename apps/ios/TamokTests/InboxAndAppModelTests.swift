import Foundation
import SwiftTerm
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing
import UIKit

/// The inbox's app-side pieces of TAM-22: repo monograms, decoded logos and the stored view choices.
@Suite(.timeLimit(.minutes(5)))
struct InboxViewsTests {
  @Test func searchButtonTracksTheSearchFieldIndependentlyOfTheGroupPicker() {
    let scroll = InboxHeaderScroll()
    scroll.measuredSearch(bottom: 300)
    scroll.measuredControls(bottom: 350)
    #expect(!scroll.searchAboveViewport)
    scroll.scrolled(to: 299)
    #expect(!scroll.searchAboveViewport)
    scroll.scrolled(to: 300)
    #expect(scroll.searchAboveViewport && !scroll.controlsAboveViewport)
    scroll.scrolled(to: 360)
    #expect(scroll.searchAboveViewport && scroll.controlsAboveViewport)
    scroll.scrolled(to: 250)
    #expect(!scroll.searchAboveViewport)
    scroll.scrolled(to: 360)
    scroll.measuredSearch(bottom: nil)
    #expect(!scroll.searchAboveViewport)
  }

  @Test func monogramsTakeTheFirstLetterOfTheFirstTwoWords() {
    #expect(RepoMonogram.letters("marketing-site") == "MS")
    #expect(RepoMonogram.letters("webshop") == "W")
    #expect(RepoMonogram.letters("smart_eating.v2") == "SE")
    #expect(RepoMonogram.letters("ai workshop") == "AW")
    #expect(RepoMonogram.letters("--") == "?")
  }

  @Test func logosDecodeOnceAndJunkDoesNot() throws {
    let png = try #require(Data(base64Encoded: """
    iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGNQnpIFRwzEcQDRcxIRPbXJ3QAAAABJRU5ErkJggg==
    """))
    let logo = RepoLogo(repoId: "/r", hash: HostStore.logoHash(png), contentType: "image/png", data: png)
    let image = try #require(RepoLogoImages.thumbnail(logo))
    #expect(RepoLogoImages.thumbnail(logo) === image)
    let junk = RepoLogo(repoId: "/j", hash: "junk", contentType: "image/png", data: Data("<svg/>".utf8))
    #expect(RepoLogoImages.thumbnail(junk) == nil)
  }

  @Test func uiTestsCanStartFromTheDefaultChoices() throws {
    let defaults = try #require(UserDefaults(suiteName: "tamok-inbox-reset-test"))
    defaults.set("folder", forKey: InboxStorageKey.mode)
    defaults.set("x", forKey: InboxStorageKey.pinned)
    InboxStorageKey.resetForUITestsIfAsked(defaults)
    #expect(defaults.string(forKey: InboxStorageKey.mode) == "folder", "nothing is reset unless asked")
    defaults.set(true, forKey: "TamokResetInboxViews")
    InboxStorageKey.resetForUITestsIfAsked(defaults)
    #expect(defaults.string(forKey: InboxStorageKey.mode) == nil && defaults
      .string(forKey: InboxStorageKey.pinned) == nil)
    defaults.removePersistentDomain(forName: "tamok-inbox-reset-test")
  }

  @Test func viewChoicesAreStoredUnderStableKeys() {
    // UI tests and older installs rely on these names; renaming one silently resets every phone's choice.
    #expect(InboxStorageKey.mode == "inboxMode" && InboxStorageKey.sort == "inboxSort")
    #expect(InboxStorageKey.pinned == "pinnedSessions" && InboxStorageKey.favourites == "favouriteRepos")
    #expect(InboxMode(rawValue: "folder") == .folder && InboxSort(rawValue: "nameAZ") == .nameAZ)
    #expect(InboxStorageKey.activeOnly == "inboxActiveOnly")
  }

  @Test func theActiveFilterIsRememberedPerDeviceAndResetForUITests() throws {
    let suite = "tamok-inbox-active-filter-test"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(defaults.bool(forKey: InboxStorageKey.activeOnly) == false, "off until the user turns it on")
    defaults.set(true, forKey: InboxStorageKey.activeOnly)
    #expect(UserDefaults(suiteName: suite)?.bool(forKey: InboxStorageKey.activeOnly) == true)
    #expect(InboxStorageKey.all.contains(InboxStorageKey.activeOnly))
    defaults.set(true, forKey: "TamokResetInboxViews")
    InboxStorageKey.resetForUITestsIfAsked(defaults)
    #expect(defaults.object(forKey: InboxStorageKey.activeOnly) == nil)
  }

  @Test func theActiveFilterReadsItsCountAndStateToVoiceOver() {
    #expect(InboxActiveFilterBar.accessibilityLabel(count: 12) == "Active, 12 sessions")
    #expect(InboxActiveFilterBar.accessibilityLabel(count: 1) == "Active, 1 session")
    #expect(InboxActiveFilterBar.accessibilityLabel(count: 0) == "Active, no sessions")
    #expect(InboxActiveFilterBar.accessibilityValue(isOn: true) == "Filter on")
    #expect(InboxActiveFilterBar.accessibilityValue(isOn: false) == "Filter off")
  }
}

@Suite(.timeLimit(.minutes(5)))
struct FormattingTests {
  @Test func ageIsCompact() {
    let now = Date(timeIntervalSince1970: 100_000)
    #expect(SessionFormatting.age(from: now.addingTimeInterval(-3), now: now) == "now")
    #expect(SessionFormatting.age(from: now.addingTimeInterval(-40), now: now) == "40s")
    #expect(SessionFormatting.age(from: now.addingTimeInterval(-185), now: now) == "3m")
    #expect(SessionFormatting.age(from: now.addingTimeInterval(-7300), now: now) == "2h")
    #expect(SessionFormatting.age(from: now.addingTimeInterval(-90000), now: now) == "1d")
  }

  @Test func repoLineUsesTheMainRepoAndBranch() {
    let session = SessionSummary(
      id: "s", title: "t", agent: "codex", source: "zmx", cwd: "/x/api/.worktrees/cache", state: .idle,
      statusSource: .heuristic, updatedAt: Date(), repoRoot: "/x/api", branch: "feat/cache"
    )
    #expect(SessionFormatting.repoLine(session) == "api · feat/cache")
    #expect(StatusStyle.isUncertain(session.statusSource))
    #expect(AgentStyle.name(for: "codex") == "Codex")
    #expect(AgentStyle.name(for: "pi") == "Pi")
    #expect(AgentStyle.symbol(for: "pi") == "function")
  }

  @Test func statusLabelsNameTheReason() {
    #expect(StatusStyle.label(for: .needsYou(reason: .permission)) == "Needs approval")
    #expect(StatusStyle.group(for: .needsYou(reason: .question)) == "Needs you")
  }

  @Test func composerPreviewShowsLineBreaks() {
    #expect(!SendPreview.needsPreview("Single line 👩‍💻"))
    #expect(SendPreview.needsPreview("one\ntwo"))
    #expect(SendPreview.needsPreview("one\ttwo"))
    #expect(SendPreview.visible("\r\n\u{1B}") == "␍⏎\n␛")
    #expect(SendPreview.visible("a\tb\nc") == "a⇥b⏎\nc")
  }

  @Test func switcherFollowsDeliberateTravelAndExpandsAtTheTopOrOnTap() {
    let scroll = SessionSwitcherScroll()
    scroll.scrolled(from: 400, to: 410)
    scroll.scrolled(from: 410, to: 407)
    #expect(!scroll.compact)
    scroll.scrolled(from: 407, to: 425)
    #expect(scroll.compact)
    scroll.scrolled(from: 425, to: 420)
    #expect(scroll.compact)
    scroll.scrolled(from: 420, to: 400)
    #expect(!scroll.compact)
    scroll.scrolled(from: 0, to: 24)
    #expect(scroll.compact)
    scroll.scrolled(from: 24, to: 1)
    #expect(!scroll.compact)
    scroll.scrolled(from: 1, to: 50)
    scroll.expand()
    scroll.scrolled(from: 50, to: 51)
    #expect(!scroll.compact)
  }

  @Test func sessionPickerRestoresAtTheScrollEdge() {
    var scroll = SessionHeaderScroll()
    scroll.scrolled(distance: 20)
    #expect(!scroll.collapsed)
    scroll.scrolled(distance: 80)
    #expect(scroll.collapsed)
    scroll.scrolled(distance: 20)
    #expect(scroll.collapsed)
    scroll.scrolled(distance: 0)
    #expect(!scroll.collapsed)
  }

  @Test func fallbackFontFitsTheHostColumns() {
    #expect(TerminalLayout.fittingFontSize(width: 402, columns: 80) == 8)
    #expect(TerminalLayout.fittingFontSize(width: 402, columns: 400) == TerminalLayout.minFontSize)
  }

  @Test func bannerTitles() {
    #expect(ConnectionBanner.title(for: .live, isDemo: false) == "Live")
    #expect(ConnectionBanner.title(for: .reconnecting(since: Date(), attempt: 1), isDemo: false) == "Reconnecting…")
    #expect(ConnectionBanner.title(for: .offline(since: Date(), reason: "x"), isDemo: false).hasPrefix("Lost since"))
  }
}

/// Complete, synthetic VT captures. All coordinates in the escape sequences are one-based.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TerminalScreenTests {
  private let csi = "\u{1B}["

  private func screen(_ vt: String, columns: Int? = 132, rows: Int? = 42) -> ScreenSnapshot {
    ScreenSnapshot(sessionId: "fixture", columns: columns, rows: rows, vt: vt, capturedAt: Date())
  }

  private var codex: ScreenSnapshot {
    let prompt = csi + "40;1H" + csi + "48;5;240m› " + String(repeating: " ", count: 130)
    let footer = csi + "0m" + csi + "42;125H" + csi + "32m8k left" + csi + "0m"
    return screen(csi + "8;24;80tRun summary\nCompleted" + prompt + footer + csi + "40;3H")
  }

  private func verifyCodex(_ view: TerminalScreenContainer) throws {
    #expect(!view.terminal.isUserInteractionEnabled)
    let grid = try #require(view.terminal.terminalContentSnapshot(region: .viewport))
    try #require(grid.dimensions == TerminalDimensions(cols: 132, rows: 42))
    #expect(grid.rows[1].text == "Completed")
    #expect(grid.rows[39].cells[0].text == "›")
    #expect(grid.rows[39].cells[131].attribute.bg == .ansi256(code: 240))
    #expect(grid.rows[40].text.isEmpty)
    #expect(grid.rows[41].text.hasSuffix("8k left"))
    #expect(grid.rows[41].cells[124].attribute.fg == .ansi256(code: 2))
    #expect(grid.cursorColumn == 2 && grid.cursorRow == 39)
  }

  @Test func wideCodexGridSurvivesKeyboardZoomPanAndReturningToTerminal() throws {
    let view = TerminalScreenContainer()
    view.show(codex) // SwiftUI may deliver the snapshot before the first layout.
    view.frame.size = CGSize(width: 390, height: 610)
    view.layoutIfNeeded()
    #expect(abs(view.contentSize.width - 390) <= 1)
    try verifyCodex(view)

    let fit = view.zoomScale
    view.frame.size.height = 210
    view.layoutIfNeeded()
    #expect(view.zoomScale == fit)
    view.frame.size.width = 320
    view.layoutIfNeeded()
    #expect(abs(view.contentSize.width - 320) <= 1)
    view.setZoomScale(1.5, animated: false)
    view.contentOffset = CGPoint(x: 110, y: 90)
    view.frame.size.width = 350
    view.layoutIfNeeded()
    let panned = view.contentOffset
    view.show(screen(codex.vt + csi + "0m"))
    #expect(view.zoomScale == 1.5 && panned.x > 0 && view.contentOffset == panned)
    try verifyCodex(view)

    let returned = TerminalScreenContainer()
    returned.frame = view.frame
    returned.show(codex)
    returned.layoutIfNeeded()
    try verifyCodex(returned)
  }

  @Test func claudeRedrawStartsWithCleanModesCellsAndCursorAfterResize() throws {
    let view = TerminalScreenContainer()
    view.frame.size = CGSize(width: 390, height: 610)
    // The old question remains in the normal buffer underneath a full-screen dialog.
    let question = csi + "7;1H" + csi + "45mPrevious question" + csi + "0m"
    let old = question + csi + "?1049h" + csi + "4;30r" + csi + "?6h" + "Dialog"
    let redraw = csi + "?1049l" + csi + "HReview\nDone" + csi + "32;1H" + csi + "36m❯ " + csi + "0m"
    let frame = screen(redraw)
    for _ in 0 ..< 2 {
      view.show(screen(old))
      view.show(frame)
      let grid = try #require(view.terminal.terminalContentSnapshot(region: .viewport))
      #expect(!grid.inputState.isAlternateBuffer)
      #expect(grid.rows[0].text == "Review" && grid.rows[1].text == "Done")
      #expect(grid.rows[6].text.isEmpty && grid.rows[6].cells[0].attribute.bg == .defaultColor)
      #expect(grid.rows[31].cells[0].attribute.fg == .ansi256(code: 6))
      #expect(grid.cursorColumn == 2 && grid.cursorRow == 31)
    }
    view.show(screen(redraw, columns: 96, rows: 34)) // identical bytes, new host dimensions
    let resized = try #require(view.terminal.terminalContentSnapshot(region: .viewport))
    #expect(resized.dimensions == TerminalDimensions(cols: 96, rows: 34))
    #expect(resized.rows[31].text.hasPrefix("❯") && resized.rows[33].text.isEmpty)
    #expect(resized.cursorColumn == 2 && resized.cursorRow == 31)
    #expect(resized.rows[31].cells[0].attribute.fg == .ansi256(code: 6))
  }

  @Test func unknownHostSizeUsesBoundedFallback() {
    let size = TerminalLayout.clampedSize(screen("", columns: nil, rows: nil))
    #expect(size.columns == 80 && size.rows == 24)
    let capped = TerminalLayout.clampedSize(screen("", columns: .max, rows: .max))
    #expect(capped.columns == 500 && capped.rows == 300)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct AppModelTests {
  func defaults() -> UserDefaults {
    let name = "tamok-tests-\(UUID().uuidString)"
    return UserDefaults(suiteName: name) ?? .standard
  }

  /// Never the real Keychain.
  func model(_ legacy: HostCredentials? = nil, defaults: UserDefaults? = nil) -> AppModel {
    AppModel(
      credentialStore: InMemoryCredentialStore(legacy), hostStore: InMemoryHostRecordStore(),
      defaults: defaults ?? self.defaults()
    )
  }

  @Test func startsOnWelcomeWithoutCredentials() {
    let model = model()
    #expect(model.phase == .welcome)
    #expect(model.hosts.isEmpty)
  }

  @Test func demoFlagStartsTwoDemoMachines() async {
    let defaults = defaults()
    defaults.set(true, forKey: AppModel.demoDefaultsKey)
    let model = model(defaults: defaults)
    #expect(model.phase == .connected)
    #expect(model.isDemo)
    #expect(model.hosts.map(\.name) == ["Robin's MacBook Pro", "Mac mini"])
    let live = await waitFor {
      model.hosts.allSatisfy { $0.store.connection == .live } && model.hosts[0].store.sessions.count == 5
        && model.hosts[1].store.sessions.count == 2
    }
    #expect(live)
    model.stopDemo()
    #expect(model.phase == .welcome)
    #expect(model.hosts.isEmpty)
    #expect(!defaults.bool(forKey: AppModel.demoDefaultsKey))
  }

  @Test func unpairForgetsTheHost() throws {
    let endpoint = try HostEndpoint(userInput: "mac.example.ts.net")
    let legacy = InMemoryCredentialStore(
      HostCredentials(endpoint: endpoint, deviceId: "d", token: "t", hostName: "mac")
    )
    let records = InMemoryHostRecordStore()
    let model = AppModel(credentialStore: legacy, hostStore: records, defaults: defaults())
    #expect(model.phase == .connected)
    #expect(model.hostName == "mac")
    model.unpair()
    #expect(model.phase == .welcome)
    #expect(legacy.stored == nil)
    #expect(try records.loadAll().isEmpty)
  }

  @Test func invalidHostIsExplainedWithoutNetwork() async {
    let model = model()
    await model.pair(hostInput: "http://not-loopback.example", code: "123")
    #expect(model.pairingError == PairingError.invalidHostURL.message)
    #expect(model.phase == .welcome)
  }

  func waitFor(_ condition: () -> Bool) async -> Bool {
    for _ in 0 ..< 200 {
      if condition() {
        return true
      }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
  }
}

@Suite(.timeLimit(.minutes(5)))
struct KeychainCredentialStoreTests {
  @Test func roundTripsAndDeletes() throws {
    let store = KeychainCredentialStore(service: "com.hardmax.tamok.tests", account: UUID().uuidString)
    let endpoint = try HostEndpoint(userInput: "mac.example.ts.net")
    let credentials = HostCredentials(endpoint: endpoint, deviceId: "dev", token: "secret", hostName: "mac")
    #expect(try store.load() == nil)
    try store.save(credentials)
    #expect(try store.load() == credentials)
    var rotated = credentials
    rotated.token = "rotated"
    try store.save(rotated)
    #expect(try store.load()?.token == "rotated")
    try store.delete()
    #expect(try store.load() == nil)
  }
}
