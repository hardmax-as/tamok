import AppKit
import Foundation
@testable import TamokWorkspace
import Testing

/// Tamok Workspace → Open-Source Licenses… shows the generated THIRD-PARTY-NOTICES.txt it ships with.
@Suite(.timeLimit(.minutes(1)))
struct OpenSourceLicensesTests {
  private static let repositoryRoot = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  @Test func bundledNoticesLoadWithTheRequiredLicences() throws {
    let text = try #require(OpenSourceLicenses.load())
    for marker in [
      "Apache License", "APSL", "SwiftTerm", "xterm.js", "Sparkle", "EXTERNAL LICENSES", "sentry-cocoa 9.36.1",
      "hummingbird", "libghostty-vt",
    ] {
      #expect(text.contains(marker), "missing \(marker)")
    }
  }

  @Test func bundledNoticesMatchTheGeneratedFile() throws {
    let bundled = try #require(OpenSourceLicenses.load())
    let generated = try String(
      contentsOf: Self.repositoryRoot.appending(path: OpenSourceLicenses.fileName), encoding: .utf8
    )
    #expect(bundled == generated, "run scripts/generate-third-party-notices")
  }

  @Test func contentsResourcesWinAndAMissingFileIsNotACrash() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "licenses-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let empty = root.appending(path: "empty")
    let resources = root.appending(path: "Resources")
    for directory in [empty, resources] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    try Data("fixture notices\n".utf8).write(to: resources.appending(path: OpenSourceLicenses.fileName))

    #expect(OpenSourceLicenses.load(searching: [empty]) == nil)
    #expect(OpenSourceLicenses.load(searching: [empty, resources]) == "fixture notices\n")
    #expect(OpenSourceLicenses.url(searching: [resources])?.lastPathComponent == OpenSourceLicenses.fileName)
  }

  @Test func textViewIsReadOnlySelectableAndSearchable() throws {
    let scrollView = OpenSourceLicensesTextView.makeScrollView(text: "Apache License\nVersion 2.0\n")
    let textView = try #require(scrollView.documentView as? NSTextView)
    #expect(!textView.isEditable)
    #expect(textView.isSelectable)
    #expect(textView.usesFindBar)
    #expect(textView.string == "Apache License\nVersion 2.0\n")
    #expect(textView.accessibilityLabel() == "Open-source licenses")
  }
}
