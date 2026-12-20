import SwiftUI
import TamokProtocol

/// Native macOS sheet for managing local-first host automations (`TAM-249`).
struct AutomationsSheet: View {
  @Environment(\.dismiss) private var dismiss
  @State private var model: AutomationsSheetModel
  @State private var deletingRule: AutomationRule?

  init(helper: URL, dataDirectory: URL) {
    _model = State(initialValue: AutomationsSheetModel(
      backend: .bundledHelper(helper: helper, dataDirectory: dataDirectory)
    ))
  }

  init(model: AutomationsSheetModel) {
    _model = State(initialValue: model)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Label("Local Automations", systemImage: "clock.badge.checkmark")
          .font(.title3.weight(.semibold))
        Spacer()
        Button("Refresh") { Task { await model.refresh() } }
          .disabled(model.busy)
        Button("Done") { dismiss() }
          .keyboardShortcut(.cancelAction)
      }

      HStack(spacing: 8) {
        Image(systemName: model.snapshot.quotaGuardPaused ? "pause.circle.fill" : "checkmark.shield.fill")
          .foregroundStyle(model.snapshot.quotaGuardPaused ? .orange : .green)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: model.quotaSummary).font(.subheadline.weight(.medium))
          Text(
            "Starts new isolated \(Text(verbatim: "auto/...").font(.caption.monospaced())) "
              + "worktree branches only. Never writes to existing sessions, pushes to main, or merges."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
      .accessibilityIdentifier("workspace.automations.quotaBanner")

      if let error = model.errorMessage {
        Text(verbatim: error).font(.caption).foregroundStyle(.red)
      }

      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          createRuleCard
          rulesListCard
          recentRunsCard
        }
      }
    }
    .padding(20)
    .frame(width: 580, height: 620)
    .task { await model.refresh() }
    .alert(
      deletingRule.map { "Delete “\($0.name)”?" } ?? "",
      isPresented: Binding(
        get: { deletingRule != nil },
        set: {
          if !$0 {
            deletingRule = nil
          }
        }
      ),
      presenting: deletingRule
    ) { rule in
      Button("Cancel", role: .cancel) { deletingRule = nil }
      Button("Delete", role: .destructive) {
        deletingRule = nil
        Task { await model.delete(ruleId: rule.id) }
      }
    } message: { _ in
      Text("This removes the automation rule. Existing worktrees and branches are not deleted.")
    }
  }

  private var createRuleCard: some View {
    GroupBox("New Automation") {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Picker("Template", selection: Binding(
            get: { model.draftTemplate },
            set: { model.selectTemplate($0) }
          )) {
            ForEach(AutomationTemplate.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
          }
          Picker("Agent", selection: $model.draftAgent) {
            ForEach(StartAgent.allCases, id: \.self) { Text(verbatim: $0.displayName).tag($0) }
          }
        }
        HStack {
          TextField("Name", text: $model.draftName)
          TextField("/path/to/git/repo", text: $model.draftRepoPath)
        }
        HStack {
          Picker("Trigger", selection: $model.draftTrigger) {
            ForEach(MacAutomationTriggerKind.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
          }
          if model.draftTrigger == .interval {
            Stepper(
              "\(model.draftIntervalMinutes) min",
              value: $model.draftIntervalMinutes, in: 15 ... 1440, step: 15
            )
          } else if model.draftTrigger == .daily {
            Stepper("H:\(model.draftDailyHour)", value: $model.draftDailyHour, in: 0 ... 23)
            Stepper("M:\(model.draftDailyMinute)", value: $model.draftDailyMinute, in: 0 ... 55, step: 5)
          }
        }
        HStack {
          Stepper(
            "Pause at \(model.draftQuotaPausePercent)% weekly",
            value: $model.draftQuotaPausePercent,
            in: 50 ... AutomationLimits.maxWeeklyQuotaPausePercent,
            step: 5
          )
          Spacer()
          Button("Add Automation") { Task { _ = await model.addRule() } }
            .buttonStyle(.borderedProminent)
            .disabled(model.busy)
            .accessibilityIdentifier("workspace.automations.add")
        }
        TextField("Optional custom prompt (required for Custom template)", text: $model.draftPrompt)
      }
      .padding(6)
    }
  }

  private var rulesListCard: some View {
    GroupBox("Configured Rules (\(model.snapshot.rules.count))") {
      if model.snapshot.rules.isEmpty {
        Text("No automations configured yet.")
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(6)
      } else {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(model.snapshot.rules) { rule in
            ruleRow(rule)
          }
        }
        .padding(6)
      }
    }
  }

  private func ruleRow(_ rule: AutomationRule) -> some View {
    let subtitle = "\(rule.template.title) · \(rule.agentKind.displayName) · "
      + "\(rule.trigger.displayLabel) · \(rule.weeklyQuotaPausePercent)%"
    return HStack(alignment: .center, spacing: 8) {
      Toggle("Enable \(rule.name)", isOn: Binding(
        get: { rule.enabled },
        set: { enabled in Task { await model.toggle(rule: rule, enabled: enabled) } }
      ))
      .labelsHidden()
      .disabled(model.busy)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: rule.name).font(.subheadline.weight(.medium))
        Text(verbatim: subtitle)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Button("Run Now") { Task { await model.runNow(ruleId: rule.id) } }
        .controlSize(.small)
        .disabled(model.runningRuleID != nil)
      Button("Delete", role: .destructive) { deletingRule = rule }
        .controlSize(.small)
        .disabled(model.busy)
    }
  }

  private var recentRunsCard: some View {
    GroupBox("Recent Runs (\(model.snapshot.recentRuns.count))") {
      if model.snapshot.recentRuns.isEmpty {
        Text("No runs recorded yet.")
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(6)
      } else {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(model.snapshot.recentRuns.prefix(15)) { run in
            VStack(alignment: .leading, spacing: 2) {
              HStack {
                Text(verbatim: run.outcome.title).font(.caption.weight(.semibold))
                Spacer()
                Text(verbatim: WorkspaceLocale.abbreviatedDateTime(run.startedAt))
                  .font(.caption2)
                  .foregroundStyle(.secondary)
              }
              Text(verbatim: run.summary).font(.caption)
              if let branch = run.worktreeBranch {
                Text(verbatim: branch).font(.caption2.monospaced()).foregroundStyle(.secondary)
              }
            }
          }
        }
        .padding(6)
      }
    }
  }
}
