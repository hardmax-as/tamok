import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)), .serialized)
struct HostedFolderSnapshotTests {
  @Test(arguments: TamokSnapshot.Appearance.allCases, [DynamicTypeSize.large, .accessibility3])
  func folderSections(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) throws {
    let now = Date(timeIntervalSince1970: 1000)
    let sections = makeSections(now: now)
    let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
    let model = AppModel(
      credentialStore: InMemoryCredentialStore(),
      hostStore: InMemoryHostRecordStore(),
      defaults: defaults,
      pushKeys: nil
    )
    let view = VStack(alignment: .leading, spacing: 12) {
      ForEach(sections) { section in
        HostedFolderHeader(
          title: section.definition?.name ?? "Ungrouped",
          tint: section.definition?.tint,
          sessions: section.folders.flatMap(\.sessions),
          collapsed: section.definition?.name == "Review"
        ) {}
        if section.definition?.name == "Programming projects" {
          ForEach(section.folders) { folder in
            InboxGroupView(
              group: folder,
              collapsed: false,
              now: now,
              merged: section.inbox,
              pinned: [],
              openStart: { _ in },
              toggleCollapsed: {},
              toggleFavourite: { _ in },
              togglePin: { _ in }
            )
            .padding(.leading, 12)
          }
        }
      }
      Spacer(minLength: 0)
    }
    .padding().frame(maxWidth: .infinity, alignment: .leading).background(Palette.page)
    .environment(model).environment(\._accessibilityReduceMotion, true)
    TamokSnapshot.assert(
      view,
      named: "\(appearance.rawValue)-\(TamokSnapshot.name(size))",
      appearance: appearance,
      size: size,
      height: size.isAccessibilitySize ? 1180 : 490
    )
  }

  private func makeSections(now: Date) -> [HostedFolderSection] {
    let store = HostStore()
    let demo = DemoHost()
    let host = HostLink(
      id: "fixture", record: nil, demoProfile: nil, store: store,
      connection: HostConnection(store: store, deviceId: "fixture") { DemoTransport(host: demo) }
    )
    let work = InboxGroupDefinition(id: UUID(), name: "Programming projects", tint: .slate)
    let review = InboxGroupDefinition(id: UUID(), name: "Review", tint: .stone)
    let rows = [
      SessionSummary(
        id: "sync",
        title: "Fix sync on wake",
        agent: "codex",
        source: "tmux",
        cwd: "/dev/Atlas",
        state: .working,
        statusSource: .hook,
        updatedAt: now
      ),
      SessionSummary(
        id: "review",
        title: "Review changes",
        agent: "claude",
        source: "tmux",
        cwd: "/dev/Field",
        state: .needsYou(reason: .permission),
        statusSource: .hook,
        updatedAt: now
      ),
    ]
    store.apply(.snapshot(seq: 1, sessions: rows))
    store.apply(.groups(InboxGroups(groups: [work, review], folders: ["/dev/Atlas": work.id, "/dev/Field": review.id])))
    return HostedFolderSection.make(hosts: [host], preferences: .init(mode: .folder), now: now, query: "")
  }
}
