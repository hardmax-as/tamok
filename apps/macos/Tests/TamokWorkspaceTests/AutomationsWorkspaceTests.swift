import Foundation
import Synchronization
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Unit tests for macOS `AutomationsSheetModel` and bundled helper CLI arguments (`TAM-249`).
@Suite(.timeLimit(.minutes(5)))
struct AutomationsWorkspaceTests {
  private final nonisolated class StubState: Sendable {
    let snapshot: Mutex<AutomationsSnapshot>
    let failDelete = Mutex(false)

    init(_ snapshot: AutomationsSnapshot) {
      self.snapshot = Mutex(snapshot)
    }

    func backend() -> AutomationsSheetBackend {
      AutomationsSheetBackend(
        load: { self.snapshot.withLock { $0 } },
        save: { rule in
          self.snapshot.withLock { snap in
            snap.rules.append(rule)
            return AutomationRuleUpsertResponse(rule: rule, snapshot: snap)
          }
        },
        toggle: { id, enabled in
          self.snapshot.withLock { snap in
            guard let idx = snap.rules.firstIndex(where: { $0.id == id }) else { return nil }
            snap.rules[idx].enabled = enabled
            return AutomationRuleUpsertResponse(rule: snap.rules[idx], snapshot: snap)
          }
        },
        delete: { id in
          if self.failDelete.withLock({ $0 }) {
            return nil
          }
          return self.snapshot.withLock { snap in
            snap.rules.removeAll { $0.id == id }
            return AutomationDeleteResponse(deletedId: id, snapshot: snap)
          }
        },
        runNow: { id in
          self.snapshot.withLock { snap in
            let record = AutomationRunRecord(
              id: "run-1", ruleId: id, startedAt: Date(timeIntervalSince1970: 1_800_000_000),
              outcome: .pausedQuotaGuard, summary: "Paused by quota guard: 83% >= 80%."
            )
            snap.recentRuns.insert(record, at: 0)
            return AutomationRunResponse(record: record, snapshot: snap)
          }
        }
      )
    }
  }

  @Test func buildsValidCLIArgumentsForEveryTriggerType() {
    let intervalRule = AutomationRule(
      id: "r1", name: "Lint Check", enabled: false, repoPath: "/Users/example/tamok",
      agentKind: .codex, template: .custom, trigger: .intervalMinutes(30),
      customPrompt: "Run lint.", weeklyQuotaPausePercent: 85, inboxGroup: "Automatic"
    )
    let intervalArgs = AutomationsSheetBackend.addArguments(for: intervalRule)
    #expect(intervalArgs.contains("--interval") && intervalArgs.contains("30"))
    #expect(intervalArgs.contains("--prompt") && intervalArgs.contains("Run lint."))
    #expect(intervalArgs.contains("--disabled") && intervalArgs.last == "--json")

    let dailyRule = AutomationRule(
      id: "r2", name: "Digest", repoPath: "/Users/example/tamok",
      template: .dailyDigest, trigger: .dailyAt(hour: 8, minute: 5)
    )
    let dailyArgs = AutomationsSheetBackend.addArguments(for: dailyRule)
    #expect(dailyArgs.contains("--daily") && dailyArgs.contains("08:05"))

    let prRule = AutomationRule(
      id: "r3", name: "PR", repoPath: "/Users/example/tamok",
      template: .prReview, trigger: .prReviewComments(repoPath: "/Users/example/tamok")
    )
    #expect(AutomationsSheetBackend.addArguments(for: prRule).contains("--pr-comments"))

    let ciRule = AutomationRule(
      id: "r4", name: "CI", repoPath: "/Users/example/tamok",
      template: .bugReproduction, trigger: .ciFailure(repoPath: "/Users/example/tamok")
    )
    #expect(AutomationsSheetBackend.addArguments(for: ciRule).contains("--ci-failure"))
  }

  @Test func sheetModelLoadsAddsTogglesRunsAndHandlesQuotaGuardAndFailures() async {
    let stub = StubState(AutomationsSnapshot(rules: [], recentRuns: [], quotaGuardPaused: true, weeklyPercentUsed: 83))
    let model = AutomationsSheetModel(backend: stub.backend())

    await model.refresh()
    #expect(model.quotaSummary.contains("Paused by 80% Quota Guard") && model.quotaSummary.contains("83%"))

    model.draftRepoPath = "relative/path"
    #expect(await !model.addRule())
    #expect(model.errorMessage != nil)

    model.selectTemplate(.dailyDigest)
    model.draftRepoPath = "/Users/example/dev/tamok"
    model.draftQuotaPausePercent = 120
    #expect(await model.addRule())
    #expect(model.snapshot.rules.count == 1)
    let added = model.snapshot.rules[0]
    #expect(added.weeklyQuotaPausePercent == AutomationLimits.maxWeeklyQuotaPausePercent)

    await model.toggle(rule: added, enabled: false)
    #expect(model.snapshot.rules[0].enabled == false)

    await model.runNow(ruleId: added.id)
    #expect(model.snapshot.recentRuns.first?.outcome == AutomationRunOutcome.pausedQuotaGuard)

    stub.failDelete.withLock { $0 = true }
    await model.delete(ruleId: added.id)
    #expect(model.errorMessage != nil && model.snapshot.rules.count == 1)

    stub.failDelete.withLock { $0 = false }
    await model.delete(ruleId: added.id)
    #expect(model.errorMessage == nil && model.snapshot.rules.isEmpty)
  }

  @Test func fallbackSnapshotReadsDataDirectoryOverrideAndRefusesSymlinksOrOversizedFiles() throws {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "tamok-auto-fallback-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    // Missing file returns empty snapshot.
    #expect(AutomationsSheetBackend.readFallbackSnapshot(dataDirectory: dir, environment: [:])?.rules.isEmpty == true)

    // Reads canonical dataDirectory/automations.json.
    let rule = AutomationRule(
      id: "r-disk", name: "Disk Digest", repoPath: "/Users/example/tamok",
      template: .dailyDigest, trigger: .intervalMinutes(30)
    )
    let encoded = try WireCoding.encoder().encode(AutomationsSnapshot(rules: [rule]))
    let canonical = dir.appending(path: "automations.json")
    try encoded.write(to: canonical)
    let loaded = AutomationsSheetBackend.readFallbackSnapshot(dataDirectory: dir, environment: [:])
    #expect(loaded?.rules == [rule])

    // Respects TAMOK_AUTOMATIONS_FILE override and refuses symlinks.
    let symlink = dir.appending(path: "link.json")
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: canonical)
    let envLink = ["TAMOK_AUTOMATIONS_FILE": symlink.path]
    #expect(AutomationsSheetBackend.readFallbackSnapshot(dataDirectory: dir, environment: envLink) == nil)

    // Refuses files larger than maxFallbackBytes.
    let huge = dir.appending(path: "huge.json")
    try Data(repeating: 0x20, count: AutomationsSheetBackend.maxFallbackBytes + 16).write(to: huge)
    let envHuge = ["TAMOK_AUTOMATIONS_FILE": huge.path]
    #expect(AutomationsSheetBackend.readFallbackSnapshot(dataDirectory: dir, environment: envHuge) == nil)
  }
}
