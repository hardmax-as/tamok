import SwiftUI
import TamokClient
import TamokProtocol

struct StartSessionSheet: View {
  @State private var model: StartSessionModel
  var onStarted: ((HostSessionKey) -> Void)?
  @State private var showsTemplates = false
  @Environment(\.dismiss) private var dismiss
  @Environment(AppModel.self) private var app: AppModel?

  init(model: StartSessionModel, onStarted: ((HostSessionKey) -> Void)? = nil) {
    _model = State(initialValue: model)
    self.onStarted = onStarted
  }

  var body: some View {
    NavigationStack {
      Form {
        placeSection
        agentSection
        if model.agent != .opencode, model.agent != .pi, model.conversationId.isEmpty, model.options != nil {
          StartSettingsSection(model: model)
        }
        Section("Brief") {
          Button("Choose template", systemImage: "text.badge.plus") { showsTemplates = true }
            .accessibilityIdentifier("start-templates")
          TextEditor(text: $model.brief)
            .frame(minHeight: 120)
            .accessibilityLabel("Brief")
            .accessibilityIdentifier("start-brief")
          if model.brief.utf8.count > WireLimits.maxStartBriefBytes {
            Text("The brief can be at most 16 KB.").foregroundStyle(.red)
          }
          if model.brief.isEmpty, model.conversationId.isEmpty {
            StartSuggestionList(model: model)
          }
        }
        Section {
          Text(verbatim: model.command).font(.mono(.caption)).accessibilityIdentifier("start-command")
          Text("Opens a new session on \(model.destination.host.name).")
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("start-destination-confirmation")
          if let error = model
            .error
          {
            Text(verbatim: error).foregroundStyle(.red).accessibilityIdentifier("start-error")
          }
          if let version = app?.host(id: model.destination.id)?.store.writeGate.requiredVersion {
            UpdateRequiredBar(version: version)
          } else {
            startButton
          }
        }
      }
      .disabled(model.starting)
      .resumeCancellationPrompt($model.timedOutResumeClaim) { id in
        Task { await model.cancelResumeClaim(id) }
      }
      .navigationTitle("Start an agent")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }.disabled(model.starting)
        }
      }
      .sheet(isPresented: $showsTemplates) {
        DraftTemplatePicker(draft: $model.brief, kind: .brief)
      }
      .interactiveDismissDisabled(model.starting)
      .task(id: [model.catalogId, model.selectedHostId, model.path]) { await model.load() }
    }
    .accessibilityIdentifier("start-sheet")
  }

  private var startButton: some View {
    Button {
      Task {
        if await model.start() {
          let key = model.startedKey
          dismiss()
          if let key {
            onStarted?(key)
          }
        }
      }
    } label: {
      HStack {
        Text(model.conversationId.isEmpty ? "Start" : "Resume")
        Spacer()
        if model.starting {
          ProgressView()
        } else {
          Image(systemName: "play.fill")
        }
      }
    }
    .disabled(!model.canStart)
    .accessibilityIdentifier("start-confirm")
  }

  private var placeSection: some View {
    Section("Place") {
      if model.destinations.count > 1 {
        Picker("Machine", selection: $model.selectedHostId) {
          ForEach(model.destinations) { destination in
            Text(verbatim: destination.host.name).tag(destination.id)
          }
        }
        .accessibilityIdentifier("start-machine")
      } else {
        LabeledContent("Machine") { Text(verbatim: model.destination.host.name) }
          .accessibilityIdentifier("start-machine")
      }
      NavigationLink {
        StartPlacePicker(model: model)
      } label: {
        LabeledContent("Folder", value: model.repo.name)
      }
      .accessibilityIdentifier("start-folder")
      if model.repo.kind == .git {
        Toggle("New worktree", isOn: $model.newWorktree)
          .accessibilityIdentifier("start-new-worktree")
          .onChange(of: model.newWorktree) { _, enabled in
            if enabled {
              model.path = model.repo.id; model.conversationId = ""
            }
          }
        if model.newWorktree {
          TextField("New branch name", text: $model.branch)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .accessibilityIdentifier("start-branch")
        } else if let worktrees = model.repo.worktrees, !worktrees.isEmpty {
          Picker("Worktree", selection: $model.path) {
            ForEach(worktrees, id: \.path) { tree in
              Text(verbatim: tree.branch ?? tree.path).tag(tree.path)
            }
          }
          .accessibilityIdentifier("start-place")
        }
      }
      Text(verbatim: model.path).font(.mono(.caption)).foregroundStyle(.secondary)
    }
  }

  private var agentSection: some View {
    Section("Agent") {
      Picker("Agent", selection: $model.agent) {
        Text("Claude Code").tag(StartAgent.claude)
        Text("Codex").tag(StartAgent.codex)
        if model.offersOpenCode {
          Text("OpenCode").tag(StartAgent.opencode)
        } else if model.agent == .opencode {
          Text("Choose an agent").tag(StartAgent.opencode).disabled(true)
        }
        if model.offersPi {
          Text("Pi").tag(StartAgent.pi)
        } else if model.agent == .pi {
          Text("Choose an agent").tag(StartAgent.pi).disabled(true)
        }
      }
      .accessibilityIdentifier("start-agent")
      if model.loading {
        ProgressView("Finding terminals and conversations…")
      }
      if let options = model.options, !options.targets.isEmpty {
        Picker("Terminal", selection: $model.target) {
          ForEach(options.targets, id: \.self) { target in
            Text(verbatim: target.title).tag(Optional(target))
          }
        }
        if !model.newWorktree {
          Picker("Conversation", selection: $model.conversationId) {
            Text("New conversation").tag("")
            ForEach(options.conversations.filter { $0.agent == model.agent }) { conversation in
              Text(verbatim: conversation.title + " · " + conversation.updatedAt.formatted(
                date: .abbreviated,
                time: .shortened
              ))
              .tag(conversation.id)
            }
          }
          .accessibilityIdentifier("start-conversation")
        }
      }
    }
  }
}
