import Foundation
@testable import TamokClient
import Testing

@Suite(.timeLimit(.minutes(5)))
struct AnnouncementHistoryTests {
  @Test func firstInstallAndSkippedUpdates() throws {
    let name = UUID().uuidString
    let store = try #require(UserDefaults(suiteName: name))
    defer { store.removePersistentDomain(forName: name) }
    let shipped = try page("shipped")
    let fresh = AnnouncementHistory(defaults: store, returningUser: false, pages: [shipped])
    #expect(fresh.pending().isEmpty)
    let next = try page("next")
    let later = try page("later")
    let release = [shipped, next, later]
    let update = AnnouncementHistory(defaults: store, returningUser: true, pages: release)
    #expect(update.pending().map(\.id) == ["next", "later"])
    update.didDisplay("next")
    let relaunched = AnnouncementHistory(defaults: store, returningUser: true, pages: release)
    #expect(relaunched.pending().map(\.id) == ["later"])
    relaunched.didDisplay("later")
    #expect(update.pending().isEmpty)
  }

  @Test func existingInstallSeesFirstReleaseAndOptOutSuppressesLaterFeatures() throws {
    let name = UUID().uuidString
    let store = try #require(UserDefaults(suiteName: name))
    defer { store.removePersistentDomain(forName: name) }
    let history = try AnnouncementHistory(defaults: store, returningUser: true, pages: [page("first")])
    #expect(history.pending().map(\.id) == ["first"])
    store.set(true, forKey: AnnouncementHistory.optOutKey)
    let next = try AnnouncementHistory(defaults: store, returningUser: true, pages: history.pages + [page("new")])
    #expect(next.pending().isEmpty)
    store.set(false, forKey: AnnouncementHistory.optOutKey)
    #expect(next.pending().isEmpty)
    #expect(next.pages.count == 2)
  }

  @Test func bundledPagesHaveUniqueIDsAndLocalMedia() {
    let pages = FeatureAnnouncement.bundled
    // keeper-resume describes #191 (resume saved conversations in a new terminal), which is on main.
    #expect(
      pages.contains { $0.id == "keeper-resume" },
      "pages \(pages.map(\.id)) from \(FeatureAnnouncement.resource("features.json")?.path ?? "no features.json")"
    )
    #expect(Set(pages.map(\.id)).count == pages.count)
    for page in pages {
      #expect(!page.id.isEmpty && !page.mediaDescription.isEmpty)
      #expect((2 ... 3).contains(page.paragraphs.count))
      switch page.media {
      case let .image(light, dark), let .video(_, light, dark):
        #expect(FeatureAnnouncement.artwork(light, scale: 2) != nil)
        #expect(FeatureAnnouncement.artwork(dark, scale: 3) != nil)
      case .live: break
      }
      if case let .video(file, _, _) = page.media {
        #expect(FeatureAnnouncement.resource(file)?.isFileURL == true)
      }
    }
  }

  @Test func contributorsDecodeSanitizeAndLinkToGitHubProfiles() throws {
    let decoded = try JSONDecoder().decode(FeatureAnnouncement.self, from: Data("""
    {
      "id": "open-source-credit",
      "title": "Community feature",
      "paragraphs": ["Added with help from contributors."],
      "media": { "live": { "preview": "keeperResume" } },
      "mediaDescription": "Example",
      "contributors": ["@octocat", "jane-doe", "OCTOCAT", "../evil", "bad--name", "with space", "-leading", ""]
    }
    """.utf8))
    #expect(decoded.validatedContributors == ["octocat", "jane-doe"])
    #expect(FeatureAnnouncement.gitHubProfileURL(for: "@octocat")?.absoluteString == "https://github.com/octocat")
    #expect(FeatureAnnouncement.gitHubProfileURL(for: "../evil") == nil)
    #expect(FeatureAnnouncement.gitHubProfileURL(for: "bad--name") == nil)
    #expect(try page("no-contributors").validatedContributors.isEmpty)
  }

  private func page(_ id: String) throws -> FeatureAnnouncement {
    try JSONDecoder().decode(FeatureAnnouncement.self, from: Data("""
    {"id":"\(id)","title":"Example","paragraphs":["Sample."],"media":{"live":{"preview":"keeperResume"}},
    "mediaDescription":"Example command"}
    """.utf8))
  }
}
