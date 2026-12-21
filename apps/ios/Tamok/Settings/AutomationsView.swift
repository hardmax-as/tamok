import SwiftUI
import TamokClient
import TamokProtocol

/// Host-local automations management view on iOS (`TAM-249`).
struct AutomationsView: View {
  let host: HostLink
  @State private var model: AutomationsViewModel
  @State private var showsCreateSheet = false
  @State private var pendingDeleteRule: AutomationRule?

  init(host: HostLink) {
    self.host = host
    let defaultRepo = host.store.repoCatalog?.repos.first(where: { $0.kind == .git })?.id ?? ""
    let client: any AutomationsClientProtocol = if let record = host.record {
      AutomationsClient(record: record, writeGate: host.store.writeGate)
    } else {
      InMemoryAutomationsClient(snapshot: AutomationsSnapshot(
        rules: [
          AutomationRule(
            id: "demo-digest", name: "Morning Digest", repoPath: "/Users/demo/tamok",
            template: .dailyDigest, trigger: .dailyAt(hour: 8, minute: 30)
          ),
        ],
        weeklyPercentUsed: 42
      ))
    }
    _model = State(initialValue: AutomationsViewModel(client: client, defaultRepoPath: defaultRepo))
  }

  var body: some View {
    Form {
      quotaSection
      rulesSection
      recentRunsSection
      if let error = model.errorMessage {
        Section {
          Text(verbatim: error)
            .font(.hanken(.footnote))
            .foregroundStyle(Palette.failed)
        }
        .listRowBackground(Palette.card)
      }
    }
    .settingsStyle()
    .navigationTitle("Automations")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button {
          showsCreateSheet = true
        } label: {
          Label("Add", systemImage: "plus")
        }
        .accessibilityIdentifier("automations-add-button")
      }
    }
    .sheet(isPresented: $showsCreateSheet) {
      AutomationCreateSheet(model: model, repos: host.store.repoCatalog?.repos.filter { $0.kind == .git } ?? [])
    }
    .confirmationDialog(
      "Delete Automation?",
      isPresented: Binding(
        get: { pendingDeleteRule != nil },
        set: {
          if !$0 {
            pendingDeleteRule = nil
          }
        }
      ),
      titleVisibility: .visible,
      presenting: pendingDeleteRule
    ) { rule in
      Button("Delete", role: .destructive) {
        pendingDeleteRule = nil
        Task { await model.delete(ruleId: rule.id) }
      }
      Button("Cancel", role: .cancel) {
        pendingDeleteRule = nil
      }
    } message: { rule in
      Text("“\(rule.name)” will be removed from this Mac. Existing worktrees are kept.")
    }
    .task { await model.load() }
    .refreshable { await model.load() }
    .accessibilityIdentifier("automations-view")
  }

  private var quotaSection: some View {
    Section {
      HStack(spacing: 8) {
        Image(systemName: model.snapshot.quotaGuardPaused ? "pause.circle.fill" : "checkmark.shield.fill")
          .foregroundStyle(model.snapshot.quotaGuardPaused ? Palette.needsYou : Palette.edgeWorking)
          .accessibilityHidden(true)
        Text(verbatim: model.quotaBadgeText)
          .font(.hanken(.subheadline, weight: .semibold))
          .foregroundStyle(Palette.ink)
      }
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("automations-quota-badge")
    } header: {
      Text("80% Weekly Quota Guard")
    } footer: {
      Text(
        "Automations run locally on this Mac, start only fresh isolated worktree branches, never push to main "
          + "or merge, and pause automatically once weekly usage hits the rule ceiling (default 80%)."
      )
    }
    .listRowBackground(Palette.card)
  }

  private var rulesSection: some View {
    Section {
      if model.isLoading, model.snapshot.rules.isEmpty {
        ProgressView("Loading automations…")
      } else if model.snapshot.rules.isEmpty {
        Text("No automations yet. Tap + to create one from a built-in template.")
          .font(.hanken(.footnote))
          .foregroundStyle(Palette.inkSecondary)
      } else {
        ForEach(model.snapshot.rules) { rule in
          ruleRow(rule)
        }
      }
    } header: {
      Text("Rules (\(model.snapshot.rules.count))")
    }
    .listRowBackground(Palette.card)
  }

  private func ruleRow(_ rule: AutomationRule) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Toggle(isOn: Binding(
        get: { rule.enabled },
        set: { enabled in Task { await model.toggle(rule: rule, enabled: enabled) } }
      )) {
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: rule.name)
            .font(.hanken(.body, weight: .semibold))
            .foregroundStyle(Palette.ink)
          Text(verbatim: "\(rule.template.title) · \(rule.agentKind.rawValue) · \(rule.trigger.displayLabel)")
            .font(.hanken(.caption))
            .foregroundStyle(Palette.inkSecondary)
          Text(verbatim: "Pause at \(rule.weeklyQuotaPausePercent)% · Group: \(rule.inboxGroup)")
            .font(.hanken(.caption2))
            .foregroundStyle(Palette.inkSecondary)
        }
      }
      .disabled(model.isSaving)

      HStack {
        Button {
          Task { await model.runNow(ruleId: rule.id) }
        } label: {
          if model.runningRuleID == rule.id {
            ProgressView().controlSize(.mini)
          } else {
            Label("Run Now", systemImage: "play.fill")
          }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(model.runningRuleID != nil)
        .accessibilityLabel(model.runningRuleID == rule.id ? "Running \(rule.name)" : "Run \(rule.name) now")
        .accessibilityIdentifier("automation-run-\(rule.id)")

        Spacer()

        Button("Delete", role: .destructive) {
          pendingDeleteRule = rule
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .disabled(model.isSaving)
      }
    }
    .padding(.vertical, 4)
  }

  private var recentRunsSection: some View {
    Section {
      if model.snapshot.recentRuns.isEmpty {
        Text("No runs recorded yet.")
          .font(.hanken(.footnote))
          .foregroundStyle(Palette.inkSecondary)
      } else {
        ForEach(model.snapshot.recentRuns.prefix(20)) { run in
          VStack(alignment: .leading, spacing: 3) {
            HStack {
              Text(verbatim: run.outcome.title)
                .font(.hanken(.caption, weight: .semibold))
                .foregroundStyle(outcomeColor(run.outcome))
              Spacer()
              Text(run.startedAt, style: .relative)
                .font(.hanken(.caption2))
                .foregroundStyle(Palette.inkSecondary)
            }
            Text(verbatim: run.summary)
              .font(.hanken(.footnote))
              .foregroundStyle(Palette.ink)
            if let branch = run.worktreeBranch {
              Text(verbatim: branch)
                .font(.mono(.caption2))
                .foregroundStyle(Palette.inkSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
            }
          }
          .padding(.vertical, 2)
        }
      }
    } header: {
      Text("Recent Runs")
    }
    .listRowBackground(Palette.card)
  }

  private func outcomeColor(_ outcome: AutomationRunOutcome) -> Color {
    switch outcome {
    case .started: Palette.edgeWorking
    case .pausedQuotaGuard: Palette.needsYou
    case .skippedNoEvent: Palette.inkSecondary
    case .failed: Palette.failed
    }
  }
}

private struct AutomationCreateSheet: View {
  @Bindable var model: AutomationsViewModel
  let repos: [RepoEntry]
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      Form {
        if let error = model.errorMessage {
          Section {
            Text(verbatim: error)
              .font(.hanken(.footnote))
              .foregroundStyle(Palette.failed)
              .accessibilityIdentifier("automations-create-error")
          }
          .listRowBackground(Palette.card)
        }

        Section("Template") {
          Picker("Template", selection: Binding(
            get: { model.draftTemplate },
            set: { model.applyTemplate($0) }
          )) {
            ForEach(AutomationTemplate.allCases, id: \.self) { template in
              Text(verbatim: template.title).tag(template)
            }
          }
          Text(verbatim: model.draftTemplate.summary)
            .font(.hanken(.caption))
            .foregroundStyle(Palette.inkSecondary)
          TextField("Rule name", text: $model.draftName)
          Picker("Agent", selection: $model.draftAgent) {
            ForEach(StartAgent.allCases, id: \.self) { agent in
              Text(verbatim: agent.rawValue.capitalized).tag(agent)
            }
          }
        }
        .listRowBackground(Palette.card)

        Section("Repository") {
          if !repos.isEmpty {
            Picker("Catalog repo", selection: $model.draftRepoPath) {
              if !repos.contains(where: { $0.id == model.draftRepoPath }) {
                Text(model.draftRepoPath.isEmpty ? "Choose repository" : "Custom path")
                  .tag(model.draftRepoPath)
              }
              ForEach(repos) { repo in
                Text(verbatim: repo.name).tag(repo.id)
              }
            }
          }
          TextField("/path/to/git/repo", text: $model.draftRepoPath)
            .font(.mono(.footnote))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        }
        .listRowBackground(Palette.card)

        Section("Trigger & Quota Guard") {
          Picker("Trigger", selection: $model.draftTrigger) {
            ForEach(AutomationTriggerChoice.allCases, id: \.self) { choice in
              Text(verbatim: choice.title).tag(choice)
            }
          }
          if model.draftTrigger == .interval {
            Stepper(
              "Every \(model.draftIntervalMinutes) min",
              value: $model.draftIntervalMinutes, in: 15 ... 1440, step: 15
            )
          } else if model.draftTrigger == .daily {
            Stepper("Hour: \(model.draftDailyHour)", value: $model.draftDailyHour, in: 0 ... 23)
            Stepper("Minute: \(model.draftDailyMinute)", value: $model.draftDailyMinute, in: 0 ... 55, step: 5)
          }
          Stepper(
            "Pause at \(model.draftQuotaPausePercent)% weekly usage",
            value: $model.draftQuotaPausePercent,
            in: 50 ... AutomationLimits.maxWeeklyQuotaPausePercent,
            step: 5
          )
        }
        .listRowBackground(Palette.card)

        Section("Prompt (Optional unless Custom)") {
          TextEditor(text: $model.draftCustomPrompt)
            .frame(minHeight: 80)
        }
        .listRowBackground(Palette.card)
      }
      .settingsStyle()
      .navigationTitle("New Automation")
      .navigationBarTitleDisplayMode(.inline)
      .onAppear {
        model.clearError()
        if model.draftRepoPath.isEmpty, let first = repos.first {
          model.draftRepoPath = first.id
        }
      }
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") {
            Task {
              if await model.addDraftRule() {
                dismiss()
              }
            }
          }
          .disabled(model.isSaving)
          .accessibilityIdentifier("automations-save-button")
        }
      }
    }
  }
}
