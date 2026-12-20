import Foundation
import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct SessionRowResourcesTests {
  @Test func formatsCompactCpuAndMemoryLabel() {
    let locale = Locale(identifier: "en_US")
    let busy = SessionResourceUsage(cpuPercent: 18.4, memoryBytes: 412 << 20, processes: 4, unreadable: 0)
    #expect(SessionRowResources.label(for: busy, locale: locale) == "18% · 412 MB")

    let firstSample = SessionResourceUsage(cpuPercent: nil, memoryBytes: 1536 << 20, processes: 3, unreadable: 1)
    #expect(SessionRowResources.label(for: firstSample, locale: locale) == "– · 1.5 GB")
  }

  @Test @MainActor func hidesBackendSourceLabelsAndDeduplicatesCardPreviews() {
    let keeper = SessionSummary(
      id: "keeper:r-demo", title: "Sample agent", agent: "claude", source: "keeper",
      cwd: "/Users/example/sample-repo", state: .working, statusSource: .programStatus, updatedAt: .now,
      preview: "Sample agent"
    )
    var zmx = SessionSummary(
      id: "zmx:dev", title: "Nightly backups", agent: "codex", source: "zmx",
      cwd: "/Users/example/api", state: .working, statusSource: .heuristic, updatedAt: .now,
      preview: "Listing restic snapshots"
    )
    zmx.inboxRow = InboxRow(activityLine: "Listing restic snapshots")
    var distinct = zmx
    distinct.preview = "All 212 tests pass."
    distinct.model = SessionModel(name: "claude-opus-4-6")

    #expect(SessionRow.visibleSource("keeper") == nil)
    #expect(SessionRow.visibleSource("hook") == nil)
    #expect(SessionRow.visibleSource("zmx") == nil)
    #expect(SessionRow.detailLine(for: keeper) == "sample-repo")
    #expect(SessionRow.detailLine(for: zmx) == "api")
    #expect(SessionRow.distinctPreview(for: keeper) == nil)
    #expect(SessionRow.distinctPreview(for: zmx) == nil)
    #expect(SessionRow.distinctPreview(for: distinct) == "All 212 tests pass.")
    #expect(SessionRow.compactModelTag(for: distinct) == "opus-4-6")
  }

  @Test func cleansCollisionSuffixFromHostNameAndGatesCompactPower() {
    #expect(ConnectionPill.cleanedHostName("Jakob's MacBook Pro (5)") == "Jakob's MacBook Pro")
    #expect(ConnectionPill.cleanedHostName("Studio (Work)") == "Studio (Work)")

    let fullAC = HostStatus(
      hostName: "MacBook Pro (5)",
      power: HostPower(onACPower: true, batteryPercent: 92, charging: false),
      asOf: .now
    )
    let acPill = ConnectionPill.make(
      state: .live, pairedName: "Mac", hostStatus: fullAC, latency: .milliseconds(42), isDemo: false
    )
    #expect(acPill.title == "MacBook Pro")
    #expect(acPill.compactPower == nil)

    let lowBat = HostStatus(
      hostName: "MacBook Pro (2)",
      power: HostPower(onACPower: false, batteryPercent: 29, charging: false),
      asOf: .now
    )
    let batPill = ConnectionPill.make(
      state: .live, pairedName: "Mac", hostStatus: lowBat, latency: .milliseconds(203), isDemo: false
    )
    #expect(batPill.title == "MacBook Pro")
    #expect(batPill.compactPower == "29%")
  }

  @Test @MainActor func usageStripRendersBrandIconsForAllThreeProviders() {
    let now = Date(timeIntervalSince1970: 1_795_858_200)
    let windows = [
      UsageWindow(id: "c", agent: "claude", windowMinutes: 10080, percentUsed: 51, resetsAt: now + 133_200),
      UsageWindow(id: "x", agent: "codex", windowMinutes: 10080, percentUsed: 5, resetsAt: now + 313_200),
      UsageWindow(id: "g", agent: "gemini", windowMinutes: 300, percentUsed: 20, resetsAt: now + 14400),
    ]
    let strip = UsageStrip(limits: UsageLimits(windows: windows, asOf: now), now: now)
      .frame(width: 358)
    #expect(ImageRenderer(content: strip).cgImage != nil)
  }

  @Test @MainActor func rowRendersWithLiveHostResourcesAndWithoutHost() {
    let store = HostStore()
    store.apply(.sessionResources(SessionResources(asOf: .now, sessions: [
      "keeper:r-demo": SessionResourceUsage(cpuPercent: 12.2, memoryBytes: 384 << 20, processes: 5, unreadable: 0),
    ])))
    let session = SessionSummary(
      id: "keeper:r-demo", title: "Sample agent", agent: "claude", source: "keeper",
      cwd: "/Users/example/sample-repo", state: .working, statusSource: .programStatus, updatedAt: .now
    )
    let withResources = SessionRow(
      session: session, activityTime: "now", isPinned: false, hostName: nil, connection: nil
    )
    .environment(store)
    .environment(\.locale, Locale(identifier: "en_US"))

    let renderer = ImageRenderer(content: withResources.frame(width: 350))
    #expect(renderer.cgImage != nil)

    let withoutHost = SessionRow(
      session: session, activityTime: "now", isPinned: false, hostName: nil, connection: nil
    )
    #expect(ImageRenderer(content: withoutHost.frame(width: 350)).cgImage != nil)
  }
}
