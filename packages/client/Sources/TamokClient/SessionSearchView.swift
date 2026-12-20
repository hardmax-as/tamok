import SwiftUI
import TamokProtocol

public struct SessionSearchView: View {
  let hosts: [SessionSearchHost]
  let folder: String?
  let initialQuery: String
  let open: (HostSessionKey) -> Void
  @State private var hostID: String
  @Environment(\.dismiss) private var dismiss

  public init(
    hosts: [SessionSearchHost],
    preferredHost: String? = nil,
    folder: String? = nil,
    initialQuery: String = "",
    open: @escaping (HostSessionKey) -> Void
  ) {
    self.hosts = hosts
    self.initialQuery = initialQuery
    self.folder = folder
    self.open = open
    let preferred = hosts.first { $0.id == preferredHost }
    let initial = preferred ?? hosts.first { $0.store.connection.isLive } ?? hosts.first
    _hostID = State(initialValue: initial?.id ?? "")
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Search past sessions").font(.title2.bold())
        Spacer()
        Button("Close", systemImage: "xmark.circle") { dismiss() }
          .labelStyle(.iconOnly)
          .buttonStyle(.plain)
          .foregroundStyle(.secondary)
      }
      if hosts.count > 1 || (!hosts.isEmpty && !hosts.contains(where: { $0.id == hostID })) {
        Picker("Mac", selection: $hostID) {
          ForEach(hosts) { Text(verbatim: $0.name).tag($0.id) }
        }
        .pickerStyle(.menu)
      }
      if let host = hosts.first(where: { $0.id == hostID }) {
        if host.store.connection.isLive {
          HostSearchView(host: host, folder: folder, query: initialQuery) { open(.init(hostId: host.id, sessionId: $0))
          }
          .id(host.id + (host.store.liveID?.uuidString ?? ""))
        } else {
          Text("Connect to this Mac to search its sessions.")
        }
      } else {
        Text(hosts.isEmpty ? "Pair a Mac to search its sessions." : "Choose a Mac to search its sessions.")
      }
      Spacer(minLength: 0)
    }
    .padding()
    #if os(macOS)
      .frame(minWidth: 460, idealWidth: 560, minHeight: 400, idealHeight: 490)
    #endif
  }
}

private struct HostSearchView: View {
  let host: SessionSearchHost
  let folder: String?
  let open: (String) -> Void
  @FocusState private var editing: Bool
  @State private var model = SessionSearchModel()
  @State private var query = ""
  @State private var scope = AgentSearchScope.all
  @State private var selection = 0
  @State private var offer: AgentSearchHit?
  @State private var settings = false

  init(host: SessionSearchHost, folder: String?, query: String, open: @escaping (String) -> Void) {
    self.host = host
    self.folder = folder
    self.open = open
    _query = State(initialValue: query)
    _scope = State(initialValue: folder.flatMap { host.approvedRepo($0) == nil ? nil : .worktree($0) } ?? .all)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        scopeMenu
        Spacer()
        Button("Search settings", systemImage: "gearshape") { settings = true }.labelStyle(.iconOnly)
      }
      HStack {
        Image(systemName: "magnifyingglass").accessibilityHidden(true)
        TextField("Search conversations", text: $query).focused($editing).textFieldStyle(.plain)
          .autocorrectionDisabled()
        #if os(iOS)
          .textInputAutocapitalization(.never)
        #endif
          .onSubmit { activate(selection) }.accessibilityIdentifier("session-search-query")
      }
      .padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
      if let message = model.message {
        VStack(alignment: .leading, spacing: 8) {
          Text(verbatim: message)
            .font(.callout)
            .foregroundStyle(.secondary)
          Button("Try again") { search() }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 4)
      } else if let page = model.page, !page.enabled {
        ContentUnavailableView {
          Label("Session Indexing Is Off", systemImage: "doc.text.magnifyingglass")
        } description: {
          Text("Turn on local indexing in Session Search Settings to search past conversations on this Mac.")
        } actions: {
          Button("Open Settings", systemImage: "gearshape") { settings = true }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if model.loading {
        ProgressView().controlSize(.small)
      } else if let notice = model.resultsNotice(for: query) {
        VStack(alignment: .leading, spacing: 8) {
          Text(verbatim: notice)
            .font(.callout)
            .foregroundStyle(.secondary)
          if model.page?.stillIndexing == true {
            Button("Refresh results") { search() }
              .buttonStyle(.bordered)
          }
        }
        .padding(.vertical, 4)
      }
      if model.page?.enabled != false {
        ScrollViewReader { reader in
          ScrollView {
            TimelineView(.periodic(from: .now, by: 60)) { context in
              LazyVStack(alignment: .leading, spacing: 3) {
                ForEach(Array(hits.enumerated()), id: \.offset) { index, hit in
                  Button {
                    activate(index)
                  } label: {
                    SessionSearchResultRow(hit: hit, query: query, selected: selection == index, now: context.date)
                  }
                  .id(index).buttonStyle(.plain)
                  .accessibilityIdentifier("session-search-result-\(index)")
                }
              }
            }
          }
          .onChange(of: selection) { _, next in reader.scrollTo(next) }
        }
      }
    }
    #if os(macOS)
    .onKeyPress(.downArrow) { move(1) }
    .onKeyPress(.upArrow) { move(-1) }
    #endif
    #if os(iOS)
    .scrollDismissesKeyboard(.immediately)
    .toolbar {
      ToolbarItemGroup(placement: .keyboard) {
        Spacer()
        Button("Hide keyboard") { editing = false }
          .accessibilityIdentifier("session-search-hide-keyboard")
      }
    }
    #endif
    .onAppear { editing = true; search() }
    .onDisappear { model.cancel() }
    .onChange(of: query) { search() }
    .onChange(of: scope) { search() }
    .sheet(isPresented: $settings, onDismiss: settingsDismissed) {
      NavigationStack {
        SessionSearchSettings(host: host)
          .navigationTitle("Session Search")
        #if os(iOS)
          .navigationBarTitleDisplayMode(.inline)
        #endif
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button("Done") { settings = false }
            }
          }
      }
      #if os(iOS)
      .presentationDetents([.medium, .large])
      .presentationDragIndicator(.visible)
      #else
      .frame(minWidth: 420, idealWidth: 460, minHeight: 340, idealHeight: 400)
      #endif
    }
    .sheet(isPresented: Binding(get: { offer != nil }, set: {
      if !$0 {
        offer = nil
      }
    })) {
      if let offer {
        SessionSearchResume(hit: offer, host: host, opened: open)
      }
    }
  }

  private func settingsDismissed() {
    if query.isEmpty {
      search()
    } else {
      query = ""
    }
  }

  private var hits: [AgentSearchHit] {
    model.page?.results ?? []
  }

  private var scopeMenu: some View {
    Menu {
      Button("All sessions") { scope = .all }
      if let folder, let repo = host.approvedRepo(folder) {
        Button("This worktree") { scope = .worktree(folder) }
        Button("This project") { scope = .project(repo.id) }
      }
      ForEach(host.store.repoCatalog?.repos ?? []) { repo in
        Menu(PlainText.preview(repo.name)) {
          Button("This project") { scope = .project(repo.id) }
          ForEach(repo.worktrees ?? [], id: \.path) { tree in
            Button(PlainText.preview(tree.branch ?? tree.path)) { scope = .worktree(tree.path) }
          }
          if repo.worktrees?.isEmpty != false {
            Button("This folder") { scope = .worktree(repo.id) }
          }
        }
      }
    } label: {
      let label = switch scope {
      case .all: "All sessions"
      case let .project(path): "Project · " + URL(fileURLWithPath: path).lastPathComponent
      case let .worktree(path): "Worktree · " + URL(fileURLWithPath: path).lastPathComponent
      }
      Label(PlainText.preview(label), systemImage: "line.3.horizontal.decrease")
    }
    .accessibilityIdentifier("session-search-scope")
  }

  private func search() {
    selection = 0
    model.search(query, scope: scope) { try await host.connection.searchSessions($0, scope: $1) }
  }

  private func move(_ delta: Int) -> KeyPress.Result {
    guard !hits.isEmpty else { return .ignored }
    selection = min(max(0, selection + delta), hits.count - 1)
    return .handled
  }

  private func activate(_ index: Int) {
    guard hits.indices.contains(index) else { return }
    selection = index
    let hit = hits[index]
    if let session = host.liveSession(hit) {
      open(session)
    } else {
      offer = hit
    }
  }
}
