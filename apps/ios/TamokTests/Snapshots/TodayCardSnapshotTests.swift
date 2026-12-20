import Foundation
import SwiftUI
@testable import Tamok
@testable import TamokClient
import TamokProtocol
import Testing

/// The Today card in each Fjellglass mood (TAM-54): Daggry (light) and Polarnatt (dark). The live Metal glass is
/// not part of the picture (an MTKView draws outside the layer tree a snapshot renders); what is checked is the
/// card's layout, its figures and the glass ink and scrim of each mood. The Metal tests compare the rendered
/// glass with a reference in each mood.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct TodayCardSnapshotTests {
  static func stats() -> TodayStats {
    let now = Date()
    // No agent works, so agent time does not count up between the frame and the picture.
    return TodayStats(
      dayStart: now.addingTimeInterval(-36000), agentSeconds: 4 * 3600 + 12 * 60,
      agentHoursSeconds: 25200, agentCount: 4, sessionsActive: 6, neededYou: 9, answerCount: 7,
      medianAnswerSeconds: 100, workingNow: 0, asOf: now
    )
  }

  @Test(arguments: Fjellglass.Mood.allCases)
  func todayCard(mood: Fjellglass.Mood) throws {
    let suite = "today-expanded-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: InboxStorageKey.todayCardExpanded)
    let card = TodayCard(
      stats: Self.stats(),
      statsReceivedAt: Date(),
      earnings: nil,
      earningsReceivedAt: nil,
      allowsNjunisInvitation: true
    )
    .defaultAppStorage(defaults)
    .padding(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(Palette.page)
    TamokSnapshot.assert(
      card,
      named: mood.rawValue,
      appearance: mood == .polarnatt ? .dark : .light,
      height: 460
    )
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func pageDetails(appearance: TamokSnapshot.Appearance) {
    let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(12 * 3600)
    let machines = DemoProfile.allCases.map { profile in
      var stats = DemoScript.todayStats(profile, at: now)
      stats.workingNow = 0
      // Keep one entry from each list on screen together in the details viewport.
      stats.topSessions = stats.topSessions.map { Array($0.prefix(1)) }
      stats.repositories = stats.repositories.map { Array($0.prefix(1)) }
      stats.waits = stats.waits.map { Array($0.prefix(1)) }
      return TodayMachine(id: profile.hostId, name: profile.hostName, stats: stats, receivedAt: now)
    }
    let details = ScrollView {
      TodayDetails(machines: machines, ink: .glass)
        .padding(16).todayGlass().padding(12)
    }
    .background(Palette.page)
    TamokSnapshot.assert(details, named: "today-\(appearance.rawValue)", appearance: appearance, height: 640)
    let earnings = DemoEarnings(started: now).value(at: now)
    // A future receipt keeps the extrapolated increment at zero and the live rate chip visible.
    let front = EarningsCard(earnings: earnings, receivedAt: .distantFuture, ink: .glass)
      .environment(\._accessibilityReduceMotion, true)
      .padding(16).todayGlass().padding(12).background(Palette.page)
    TamokSnapshot.assert(front, named: "earnings-\(appearance.rawValue)", appearance: appearance, height: 205)
    let back = EarningsBreakdownView(earnings: earnings, live: true, ink: .glass)
      .padding(16).todayGlass().padding(12).background(Palette.page)
    TamokSnapshot.assert(back, named: "breakdown-\(appearance.rawValue)", appearance: appearance, height: 230)
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases, [DynamicTypeSize.large, .accessibility3])
  func usageAndCollapsedToday(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) throws {
    let suite = "today-collapsed-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let now = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 12)))
    let windows = [
      UsageWindow(id: "a", agent: "claude", windowMinutes: 300, percentUsed: 81, resetsAt: now + 3600),
      UsageWindow(id: "b", agent: "codex", windowMinutes: 300, percentUsed: 97, resetsAt: now + 7200),
    ]
    let content = VStack(spacing: 8) {
      UsageStrip(limits: UsageLimits(windows: windows, asOf: now), now: now)
      TodayCard(stats: Self.stats(), statsReceivedAt: now, earnings: nil, earningsReceivedAt: nil)
    }
    .defaultAppStorage(defaults)
    .padding(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(Palette.page)
    TamokSnapshot.assert(
      content, named: "\(appearance.rawValue)-\(TamokSnapshot.name(size))",
      appearance: appearance, size: size, height: size.isAccessibilitySize ? 350 : 130
    )
  }
}
