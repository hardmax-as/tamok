import Foundation
import Observation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// The sidebar's groups of places (TAM-186).
@Suite(.timeLimit(.minutes(5)))
struct PlaceGroupTests {
  private let research = UUID()
  private let tools = UUID()

  private var groups: InboxGroups {
    InboxGroups(
      groups: [
        InboxGroupDefinition(id: research, name: "Research", tint: .slate),
        InboxGroupDefinition(id: tools, name: "Tools"),
      ],
      folders: ["/dev/notes": research, "/dev/app": tools, "/dev/cli": tools, "/dev/old": UUID()]
    )
  }

  @Test func withoutGroupsNothingChanges() {
    let places = ["/dev/app", "/dev/notes"]
    #expect(PlaceGrouping.arrange(places, groups: nil) == PlaceGrouping(groups: [], ungrouped: places))
    #expect(PlaceGrouping.arrange(places, groups: InboxGroups()) == PlaceGrouping(groups: [], ungrouped: places))
  }

  @Test func groupsKeepTheHostsOrderAndPlacesKeepTheSidebarsOrder() {
    let places = ["/dev/cli", "/dev/scratch", "/dev/notes", "/dev/app", "/dev/old"]
    let grouping = PlaceGrouping.arrange(places, groups: groups)
    #expect(grouping.groups.map(\.definition.name) == ["Research", "Tools"])
    #expect(grouping.groups.map(\.places) == [["/dev/notes"], ["/dev/cli", "/dev/app"]])
    // A place assigned to a group that no longer exists is ungrouped, like a place never assigned.
    #expect(grouping.ungrouped == ["/dev/scratch", "/dev/old"])
    // An empty group still shows, so places can be dropped into it.
    #expect(PlaceGrouping.arrange(["/dev/scratch"], groups: groups).groups.map(\.places) == [[], []])
  }

  @Test func aCollapsedGroupStillCountsWorkingAgentsAndAgentsThatNeedYou() {
    func session(_ state: SessionState, cwd: String, repo: String? = nil) -> SessionSummary {
      SessionSummary(
        id: UUID().uuidString, title: "agent", agent: "claude", source: "hook", cwd: cwd, state: state,
        statusSource: .hook, updatedAt: Date(), repoRoot: repo
      )
    }
    let sessions = [
      session(.working, cwd: "/dev/app"),
      session(.needsYou(reason: .permission), cwd: "/dev/app-feature", repo: "/dev/app"),
      session(.working, cwd: "/dev/cli"),
      session(.idle, cwd: "/dev/cli"),
      session(.working, cwd: "/dev/notes"),
    ]
    let counts = PlaceGroupCounts(sessions: sessions, places: ["/dev/app", "/dev/cli"])
    #expect(counts == PlaceGroupCounts(working: 2, needsYou: 1))
    #expect(counts.text == "2 working, 1 needs you")
    #expect(PlaceGroupCounts(needsYou: 2).text == "2 need you")
    #expect(PlaceGroupCounts().text == nil)
  }

  @Test func namesAreOneTrimmedLineAndCollapseIsRemembered() throws {
    #expect(PlaceGroupEditor.name("  Programming\nprojects  ") == "Programming projects")
    #expect(PlaceGroupEditor.name(" \n ") == nil)
    #expect(PlaceGroupEditor.name(String(repeating: "x", count: 200))?.count == InboxGroups.maxNameCharacters)
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let editor = PlaceGroupEditor(defaults: defaults)
    editor.toggle(research)
    #expect(PlaceGroupEditor(defaults: defaults).collapsed == [research])
    editor.toggle(research)
    #expect(PlaceGroupEditor(defaults: defaults).collapsed.isEmpty)
    editor.begin(.rename(tools, current: "Tools"))
    #expect(editor.draft == "Tools" && editor.naming == .rename(tools, current: "Tools"))
    editor.begin(.new(moving: "/dev/app"))
    #expect(editor.draft.isEmpty)
  }

  @Test(.timeLimit(.minutes(1))) func thisMacsHostKeepsTheGroupsAndEveryChangeGoesThroughIt() async throws {
    let server = GroupsServer(sessions: [
      SessionSummary(
        id: "a", title: "agent", agent: "claude", source: "hook", cwd: "/dev/app",
        state: .needsYou(reason: .question), statusSource: .hook, updatedAt: Date()
      ),
    ])
    let endpoint = try HostEndpoint(userInput: "127.0.0.1:47800")
    let workspace = Workspace(
      makeTransport: { _, _ in GroupsTransport(server: server) },
      records: OneRecord(endpoint: endpoint)
    )
    try await startWithGroups(workspace)
    // Opt-in: no group until the user makes one, and the hello asked for them.
    let asked = await server.askedForGroups
    #expect(workspace.placeGroups == InboxGroups() && asked)
    let places = ["/dev/app", "/dev/cli", "/dev/notes"]
    #expect(workspace.placeGrouping(places).ungrouped == places)

    try await workspace.createGroup(named: "Tools", moving: "/dev/app")
    try await workspace.createGroup(named: "Research")
    // GroupsServer queues the updated groups before acknowledging each write.
    try #require(workspace.placeGroups?.groups.count == 2 && workspace.group(of: "/dev/app") != nil)
    let toolsID = try #require(workspace.placeGroups?.groups.first?.id)
    let researchID = try #require(workspace.placeGroups?.groups.last?.id)
    try await workspace.moveToGroup("/dev/cli", group: toolsID)
    try await workspace.renameGroup(researchID, to: "Notes")
    try await workspace.setGroupTint(researchID, to: .sand)
    try await workspace.moveGroup(researchID, by: -1)
    try #require(workspace.placeGroups?.groups.map(\.id) == [researchID, toolsID])
    let reorders = await server.reorders
    #expect(reorders == [.init(previous: [toolsID, researchID], order: [researchID, toolsID])])
    let grouping = workspace.placeGrouping(places)
    #expect(grouping.groups.map(\.definition) == [
      InboxGroupDefinition(id: researchID, name: "Notes", tint: .sand),
      InboxGroupDefinition(id: toolsID, name: "Tools"),
    ])
    #expect(grouping.groups.map(\.places) == [[], ["/dev/app", "/dev/cli"]] && grouping.ungrouped == ["/dev/notes"])
    #expect(workspace.groupCounts(grouping.groups[1]) == PlaceGroupCounts(needsYou: 1))
    #expect(!workspace.canMoveGroup(researchID, by: -1) && workspace.canMoveGroup(researchID, by: 1))

    try await workspace.moveToGroup("/dev/cli", group: nil)
    try await workspace.deleteGroup(toolsID)
    try #require(workspace.placeGroups?.groups.map(\.id) == [researchID])
    #expect(workspace.placeGrouping(places).ungrouped == places)
    await #expect(throws: PlaceGroupFailure.connection("No such group")) {
      try await workspace.renameGroup(toolsID, to: "Gone")
    }
  }

  /// The sidebar lists grouped places before the places in no group, so menus and keyboard moves walk them in that
  /// order too: with C in the first group and A and B in none, C, A, B.
  @Test(.timeLimit(.minutes(1))) func navigationAndMovesFollowTheGroupedSidebarOrder() async throws {
    let domain = UUID().uuidString
    let root = URL(filePath: "/private/tmp/t186-order-" + domain)
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }
    let local = LocalWorkspace(
      defaults: defaults, home: root, environment: ["TAMOK_DATA_DIR": root.path, "HOME": root.path], zmxCandidates: []
    )
    let (a, b, c) = (root.appending(path: "a").path, root.appending(path: "b").path, root.appending(path: "c").path)
    for place in [a, b, c] {
      try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
      local.rememberFolder(place)
    }
    await local.refresh()
    let workspace = try Workspace(
      makeTransport: { _, _ in GroupsTransport(server: GroupsServer(sessions: [])) },
      records: OneRecord(endpoint: HostEndpoint(userInput: "127.0.0.1:47800")), local: local
    )
    try await startWithGroups(workspace)
    try #require(workspace.arrangedPlaces.others == [a, b, c])

    try await workspace.createGroup(named: "First", moving: c)
    try #require(workspace.group(of: c) != nil)
    #expect(workspace.arrangedPlaces.others == [c, a, b])
    #expect(workspace.placeSection(holding: c)?.places == [c] && workspace.placeSection(holding: a)?.places == [a, b])
    // Move Up and Down stay within the section the place is shown in.
    #expect(!workspace.canMovePlace(c, by: 1) && !workspace.canMovePlace(a, by: -1))
    #expect(workspace.movePlace(b, by: -1) && workspace.arrangedPlaces.others == [c, b, a])
    #expect(!workspace.movePlace(c, by: -1) && workspace.arrangedPlaces.others == [c, b, a])

    // A collapsed group only hides its rows: its places keep their slot in the order.
    try PlaceGroupEditor(defaults: defaults).toggle(#require(workspace.group(of: c)))
    #expect(workspace.arrangedPlaces.others == [c, b, a])
  }

  private func startWithGroups(_ workspace: Workspace) async throws {
    await workspace.start(restoring: nil)
    let host = try #require(workspace.hosts.first)
    // The first pong follows the hello frames, so even an omitted groups frame reaches the assertion.
    let ready = Observations { host.store.groups != nil || host.store.latency != nil }
    for await received in ready where received {
      break
    }
    try #require(workspace.groupsHost === host)
  }

  @Test(.timeLimit(.minutes(1))) func moveGroupRefusesWhenAnotherDeviceChangedTheOrder() async throws {
    let server = GroupsServer(sessions: [])
    let endpoint = try HostEndpoint(userInput: "127.0.0.1:47800")
    let workspace = Workspace(
      makeTransport: { _, _ in GroupsTransport(server: server) },
      records: OneRecord(endpoint: endpoint)
    )
    try await startWithGroups(workspace)
    try await workspace.createGroup(named: "First")
    try await workspace.createGroup(named: "Second")
    let firstID = try #require(workspace.placeGroups?.groups.first?.id)
    let secondID = try #require(workspace.placeGroups?.groups.last?.id)
    await server.setGroupOrder([secondID, firstID])

    await #expect(throws: PlaceGroupFailure.connection(
      "The group order changed on another device. Try the move again."
    )) {
      try await workspace.moveGroup(secondID, by: -1)
    }
    #expect(await server.currentOrder == [secondID, firstID])
  }

  @Test func withoutThisMacsHostGroupChangesFailWithAReason() async {
    let workspace = Workspace()
    #expect(workspace.groupsHost == nil && workspace.placeGroups == nil)
    #expect(workspace.placeGrouping(["/dev/app"]) == PlaceGrouping(groups: [], ungrouped: ["/dev/app"]))
    await #expect(throws: PlaceGroupFailure.noHost) { try await workspace.createGroup(named: "Research") }
    await #expect(throws: PlaceGroupFailure.noHost) { try await workspace.moveToGroup("/dev/app", group: nil) }
  }
}

/// A host that keeps inbox groups as tamok-host does: a full snapshot to a client that asked, after each change.
actor GroupsServer {
  struct ReorderRequest: Equatable {
    let previous: [UUID]
    let order: [UUID]
  }

  private var groups = InboxGroups()
  private let sessions: [SessionSummary]
  private(set) var askedForGroups = false
  private(set) var reorders: [ReorderRequest] = []

  var currentOrder: [UUID] {
    groups.groups.map(\.id)
  }

  init(sessions: [SessionSummary]) {
    self.sessions = sessions
  }

  func setGroupOrder(_ order: [UUID]) {
    groups.groups = order.compactMap { id in groups.groups.first { $0.id == id } }
  }

  func respond(_ frame: ClientFrame, queue: FrameQueue<ServerFrame>) async {
    switch frame {
    case let .hello(hello): await handleHello(hello, queue: queue)
    case let .ping(nonce): await queue.push(.pong(nonce: nonce))
    case let .createGroup(id, group):
      groups.groups.append(group)
      await done(id, queue)
    case let .renameGroup(id, groupID, name):
      await change(id, groupID, queue) { $0.name = name }
    case let .setGroupTint(id, groupID, tint):
      await change(id, groupID, queue) { $0.tint = tint }
    case let .deleteGroup(id, groupID): await deleteGroup(id, groupID: groupID, queue: queue)
    case let .reorderGroups(id, order):
      await legacyReorder(id, order: order, queue: queue)
    case let .reorderGroupsIfCurrent(id, previous, order):
      await reorder(id, previous: previous, order: order, queue: queue)
    case let .moveGroupMember(id, .folder(repoId), groupID):
      groups.folders[repoId] = groupID
      await done(id, queue)
    default: break
    }
  }

  private func handleHello(_ hello: Hello, queue: FrameQueue<ServerFrame>) async {
    askedForGroups = hello.groupsVersion == InboxGroups.wireVersion
    await queue.push(.snapshot(seq: 1, sessions: sessions))
    if askedForGroups {
      await queue.push(.groups(groups))
    }
  }

  private func deleteGroup(_ id: String, groupID: UUID, queue: FrameQueue<ServerFrame>) async {
    groups.groups.removeAll { $0.id == groupID }
    groups.folders = groups.folders.filter { $0.value != groupID }
    await done(id, queue)
  }

  private func legacyReorder(_ id: String, order: [UUID], queue: FrameQueue<ServerFrame>) async {
    await queue.push(.groups(groups))
    let error = order == groups.groups.map(\.id)
      ? nil
      : WireError(code: .refused, message: "Update the app to change the group order.")
    await queue.push(.writeResult(requestId: id, error: error))
  }

  private func reorder(
    _ id: String, previous: [UUID], order: [UUID], queue: FrameQueue<ServerFrame>
  ) async {
    reorders.append(ReorderRequest(previous: previous, order: order))
    guard previous == groups.groups.map(\.id) else {
      await queue.push(.writeResult(
        requestId: id,
        error: WireError(code: .refused, message: "The group order changed on another device. Try the move again.")
      ))
      return
    }
    setGroupOrder(order)
    await done(id, queue)
  }

  private func change(
    _ id: String, _ groupID: UUID, _ queue: FrameQueue<ServerFrame>, _ edit: (inout InboxGroupDefinition) -> Void
  ) async {
    guard let index = groups.groups.firstIndex(where: { $0.id == groupID }) else {
      await queue.push(.writeResult(requestId: id, error: WireError(code: .refused, message: "No such group")))
      return
    }
    edit(&groups.groups[index])
    await done(id, queue)
  }

  private func done(_ id: String, _ queue: FrameQueue<ServerFrame>) async {
    await queue.push(.groups(groups))
    await queue.push(.writeResult(requestId: id, error: nil))
  }
}

nonisolated struct GroupsTransport: HostTransport {
  let server: GroupsServer
  let queue = FrameQueue<ServerFrame>()

  func connect() async throws(ConnectionError) {}
  func send(_ frame: ClientFrame) async throws(ConnectionError) {
    await server.respond(frame, queue: queue)
  }

  func receive() async throws(ConnectionError) -> ServerFrame {
    guard let frame = await queue.next() else { throw .closed }
    return frame
  }

  func close() async {
    await queue.close()
  }
}
