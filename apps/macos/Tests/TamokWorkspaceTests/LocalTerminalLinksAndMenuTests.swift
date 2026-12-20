import AppKit
import Foundation
import SwiftTerm
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalTerminalLinksAndMenuTests {
  private struct TerminalFixture {
    let view: LocalTerminal
    let window: FixtureKeyboardWindow
    let pasteboard: NSPasteboard
  }

  private func fixture() throws -> TerminalFixture {
    _ = NSApplication.shared
    let pasteboard = NSPasteboard(name: .init("local.tamok.link-menu.\(UUID().uuidString)"))
    pasteboard.clearContents()
    let view = LocalTerminal(pasteboard: pasteboard)
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    window.contentView = view
    view.frame = NSRect(x: 0, y: 0, width: 720, height: 400)
    view.layoutSubtreeIfNeeded()
    try #require(window.makeFirstResponder(view))
    return TerminalFixture(view: view, window: window, pasteboard: pasteboard)
  }

  @Test func sanitizedWebURLAllowsOnlySafeWebSchemes() {
    #expect(TerminalLinkOpener.sanitizedWebURL(from: "https://apps.apple.com/app/id6840112966")?.scheme == "https")
    #expect(TerminalLinkOpener.sanitizedWebURL(from: "http://localhost:3000/test?a=1")?.host == "localhost")
    #expect(TerminalLinkOpener.sanitizedWebURL(from: "mailto:hello@tamok.dev")?.scheme == "mailto")

    let blocked = [
      "",
      "javascript:alert(1)",
      "file:///Applications/Calculator.app",
      "ssh://user@host",
      "data:text/html,<script>alert(1)</script>",
      "https:///missing-host",
      "https://tamok.dev/bad\nline",
      "https://tamok.dev/bad\u{0007}bell",
      "https://tamok.dev/has space",
      "https://tamok.dev/" + String(repeating: "a", count: 5000),
    ]
    for candidate in blocked {
      #expect(TerminalLinkOpener.sanitizedWebURL(from: candidate) == nil, "Expected \(candidate) to be rejected")
    }
  }

  @Test func requestOpenLinkForwardsValidatedURLAndRejectsUnsafeSchemes() throws {
    let f = try fixture()
    let view = f.view
    let window = f.window
    defer {
      window.contentView = nil
      view.terminate()
    }
    var opened: [URL] = []
    view.titles.openLink = { opened.append($0) }

    view.titles.requestOpenLink(
      source: view.renderer,
      request: TerminalLinkRequest(link: "https://tamok.dev/docs", params: [:], isExplicit: true)
    )
    view.titles.requestOpenLink(
      source: view.renderer,
      request: TerminalLinkRequest(link: "file:///bin/sh", params: [:], isExplicit: true)
    )
    view.titles.requestOpenLink(
      source: view.renderer,
      request: TerminalLinkRequest(link: "javascript:void(0)", params: [:], isExplicit: false)
    )

    #expect(try opened == [#require(URL(string: "https://tamok.dev/docs"))])
  }

  @Test func flagsChangedForwardsCommandStateWithoutReentrancy() throws {
    let f = try fixture()
    let view = f.view
    let window = f.window
    defer {
      window.contentView = nil
      view.terminate()
    }
    let press = try #require(NSEvent.keyEvent(
      with: .flagsChanged,
      location: .zero,
      modifierFlags: .command,
      timestamp: 1,
      windowNumber: window.windowNumber,
      context: nil,
      characters: "",
      charactersIgnoringModifiers: "",
      isARepeat: false,
      keyCode: 55
    ))
    let release = try #require(NSEvent.keyEvent(
      with: .flagsChanged,
      location: .zero,
      modifierFlags: [],
      timestamp: 2,
      windowNumber: window.windowNumber,
      context: nil,
      characters: "",
      charactersIgnoringModifiers: "",
      isARepeat: false,
      keyCode: 55
    ))
    view.flagsChanged(with: press)
    view.flagsChanged(with: release)
    #expect(view.renderer.linkReporting == .implicit)
    #expect(view.renderer.linkHighlightMode == .hoverWithModifier)
  }

  @Test func contextMenuOffersLinkSelectionAndSplitActions() throws {
    let f = try fixture()
    let view = f.view
    let window = f.window
    let pasteboard = f.pasteboard
    defer {
      window.contentView = nil
      view.terminate()
    }
    var opened: [URL] = []
    var splitDirections: [String] = []
    view.titles.openLink = { opened.append($0) }
    view.contextMenuActions = TerminalContextMenuActions(
      canSplit: { true },
      splitRight: { splitDirections.append("right") },
      splitDown: { splitDirections.append("down") }
    )

    view.renderer.feed(text: "Check https://tamok.dev/release. Done.\r\n")
    let topLeft = NSPoint(x: 80, y: 8)
    let menu = view.contextMenu(at: topLeft)
    let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
    #expect(titles.contains("Open Link"))
    #expect(titles.contains("Copy Link"))
    #expect(titles.contains("Copy"))
    #expect(titles.contains("Paste"))
    #expect(titles.contains("Select All"))
    #expect(titles.contains("Clear Scrollback"))
    #expect(titles.contains("Split Right"))
    #expect(titles.contains("Split Down"))

    let openItem = try #require(menu.items.first { $0.title == "Open Link" })
    view.openContextLink(openItem)
    #expect(opened.map(\.absoluteString) == ["https://tamok.dev/release"])

    let copyLinkItem = try #require(menu.items.first { $0.title == "Copy Link" })
    view.copyContextLink(copyLinkItem)
    #expect(pasteboard.string(forType: .string) == "https://tamok.dev/release")

    view.splitTerminalRight(nil)
    view.splitTerminalDown(nil)
    #expect(splitDirections == ["right", "down"])
  }

  @Test func nonAgentForegroundProcessesAllowOSC02TitlesWhileServicesStaySuppressed() {
    let nvim = LocalTitleProcess(pid: 100, started: 1, executable: "nvim", agent: nil)
    let ssh = LocalTitleProcess(pid: 101, started: 1, executable: "ssh", agent: nil)
    let claude = LocalTitleProcess(pid: 102, started: 1, executable: "claude", agent: .claude)
    let codexService = LocalTitleProcess(pid: 103, started: 1, executable: "codex-service", agent: nil)
    let opencodeCmd = LocalTitleProcess(pid: 104, started: 1, executable: "opencode-command", agent: nil)

    #expect(nvim.allowsTerminalTitle)
    #expect(ssh.allowsTerminalTitle)
    #expect(claude.allowsTerminalTitle)
    #expect(!codexService.allowsTerminalTitle)
    #expect(!opencodeCmd.allowsTerminalTitle)
  }

  @Test func openInCatalogPersistsAndUpdatesPreferredEditorLive() throws {
    let domain = "tamok.test.default-editor.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }

    let cursor = OpenInApp(id: "cursor", name: "Cursor", kind: .application(URL(filePath: "/Applications/Cursor.app")))
    let zed = OpenInApp(id: "zed", name: "Zed", kind: .application(URL(filePath: "/Applications/Zed.app")))
    let finder = OpenInApp(
      id: "finder",
      name: "Finder",
      kind: .application(URL(filePath: "/System/Library/CoreServices/Finder.app"))
    )
    let catalog = OpenInCatalog(fixed: [cursor, zed, finder])

    #expect(catalog.preferred(using: defaults)?.id == "cursor")
    catalog.setPreferred("zed", defaults: defaults)
    #expect(catalog.preferred(using: defaults)?.id == "zed")
    #expect(defaults.string(forKey: OpenInApp.lastChoiceKey) == "zed")

    let secondCatalog = OpenInCatalog(fixed: [cursor, zed, finder])
    secondCatalog.syncPreferred(from: defaults)
    #expect(secondCatalog.preferred(using: defaults)?.id == "zed")
  }
}
