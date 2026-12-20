import AppKit
import Foundation
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct RepositoryPreferencesTests {
  private func makeDefaults() throws -> (UserDefaults, String) {
    let domain = "tamok.test.preferences." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    return (defaults, domain)
  }

  @Test func sanitizesCustomTitlesAndValidatesHexColors() {
    #expect(RepositoryAppearance.sanitizeTitle("   ") == nil)
    #expect(RepositoryAppearance.sanitizeTitle("  My\nCustom\r\nRepo  ") == "My Custom Repo")
    let longTitle = String(repeating: "a", count: 120)
    #expect(RepositoryAppearance.sanitizeTitle(longTitle)?.count == RepositoryAppearance.maxTitleLength)

    #expect(RepositoryAppearance.sanitizeHex("#ff453a") == "#FF453A")
    #expect(RepositoryAppearance.sanitizeHex(" 0a84ff ") == "#0A84FF")
    #expect(RepositoryAppearance.sanitizeHex("#FFF") == nil)
    #expect(RepositoryAppearance.sanitizeHex("#GGGGGG") == nil)
    #expect(RepositoryAppearance.sanitizeHex("not-a-color") == nil)

    let appearance = RepositoryAppearance(customTitle: "  Api Server ", tintHex: "30d158")
    #expect(appearance.customTitle == "Api Server")
    #expect(appearance.tintHex == "#30D158")
    #expect(appearance.tintColor != nil)
    #expect(appearance.tintNSColor != nil)
    #expect(RepositoryAppearance.hex(from: NSColor(srgbRed: 1, green: 0, blue: 0.5, alpha: 1)) == "#FF0080")
    #expect(RepositoryTintSwatch.presets.count == 7)
  }

  @Test func persistsAndResetsAppearancesAcrossStoreInstances() throws {
    let (defaults, domain) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: domain) }

    let repoPath = "/private/tmp/tamok-pref-repo"
    let store = WorkspaceRepositoryPreferencesStore(defaults: defaults)
    #expect(store.displayTitle(for: repoPath, fallback: "tamok") == "tamok")
    #expect(store.tintColor(for: repoPath) == nil)

    store.setAppearance(RepositoryAppearance(customTitle: "Core App", tintHex: "#0A84FF"), for: repoPath)
    #expect(store.displayTitle(for: repoPath, fallback: "tamok") == "Core App")
    #expect(store.appearance(for: repoPath).tintHex == "#0A84FF")

    let reloaded = WorkspaceRepositoryPreferencesStore(defaults: defaults)
    #expect(reloaded.displayTitle(for: repoPath, fallback: "tamok") == "Core App")
    #expect(reloaded.appearance(for: repoPath).tintHex == "#0A84FF")

    reloaded.reset(for: repoPath)
    #expect(reloaded.displayTitle(for: repoPath, fallback: "tamok") == "tamok")
    #expect(reloaded.tintColor(for: repoPath) == nil)

    let afterReset = WorkspaceRepositoryPreferencesStore(defaults: defaults)
    #expect(afterReset.appearances.isEmpty)
  }

  @Test func resolvesCanonicalSymlinkedPathsToSameAppearance() throws {
    let (defaults, domain) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: domain) }

    let root = URL(filePath: "/private/tmp/tamok-pref-" + String(UUID().uuidString.prefix(8)))
    let realFolder = root.appending(path: "real-repo")
    let symlinkFolder = root.appending(path: "alias-repo")
    try FileManager.default.createDirectory(at: realFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createSymbolicLink(atPath: symlinkFolder.path, withDestinationPath: realFolder.path)

    let store = WorkspaceRepositoryPreferencesStore(defaults: defaults)
    store.setAppearance(RepositoryAppearance(customTitle: "Linked Repo", tintHex: "#BF5AF2"), for: symlinkFolder.path)

    #expect(store.displayTitle(for: realFolder.path, fallback: "real-repo") == "Linked Repo")
    #expect(store.appearance(for: realFolder.path).tintHex == "#BF5AF2")
    #expect(store.appearance(for: symlinkFolder.path).tintHex == "#BF5AF2")
  }
}
