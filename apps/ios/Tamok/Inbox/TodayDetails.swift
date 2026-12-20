import SwiftUI
import TamokProtocol

struct TodayDetails: View {
  /// The lazy stack shares one identity space across both ForEach lists.
  private enum ListRowID: Hashable {
    case session(Int)
    case wait(Int)
  }

  let machines: [TodayMachine]
  let ink: GlassCardInk

  var body: some View {
    let stats = machines.compactMap(\.stats)
    let sessions = stats.flatMap { $0.topSessions ?? [] }.sorted { $0.seconds > $1.seconds }
    let count = stats.compactMap(\.agentCount).reduce(0, +)
    LazyVStack(alignment: .leading, spacing: 6) {
      if machines.count > 1 {
        heading("By machine")
        ForEach(machines) { machine in
          machineRow(machine.name, summary: machine.summary(at: .now), id: machine.id)
        }
        machineRow("All machines", summary: .combined(machines.map { $0.summary(at: .now) }), id: "total")
      }
      heading("By session")
      if sessions.isEmpty {
        Text("No recorded work")
      }
      let sessionRows = sessions.prefix(8).enumerated().map { (id: ListRowID.session($0.offset), value: $0.element) }
      ForEach(sessionRows, id: \.id) { _, session in
        row(session.name, TodayFormat.duration(session.seconds))
      }
      if count > 8 {
        Text("and \(count - 8) more").foregroundStyle(ink.secondary)
      }
      heading("By repo")
      let repos = Dictionary(grouping: stats.flatMap { $0.repositories ?? [] }, by: \.name)
        .mapValues { $0.reduce(0) { $0 + $1.seconds } }
      if repos.isEmpty {
        Text("No recorded work")
      }
      ForEach(repos.keys.sorted(), id: \.self) { repo in row(repo, TodayFormat.duration(repos[repo])) }
      heading("Needed you")
      let waits = stats.flatMap { $0.waits ?? [] }.sorted { $0.since > $1.since }
      if waits.isEmpty {
        Text("No recorded waits")
      }
      let waitRows = waits.enumerated().map { (id: ListRowID.wait($0.offset), value: $0.element) }
      ForEach(waitRows, id: \.id) { _, wait in
        row(
          "\(wait.since.formatted(date: .omitted, time: .shortened)) · \(wait.name)",
          wait.answerSeconds.map { TodayFormat.duration($0) } ?? (wait.pending ? "Waiting" : "Unanswered")
        )
      }
    }
    .font(.hanken(.subheadline))
    .foregroundStyle(ink.primary)
  }

  private func machineRow(_ name: String, summary: TodaySummary, id: String) -> some View {
    let active = TodayFormat.duration(summary.agentTime)
    let sessions = TodayFormat.count(summary.sessionsActive)
    let waits = TodayFormat.times(summary.neededYou)
    let median = TodayFormat.duration(summary.medianAnswer)
    return VStack(alignment: .leading, spacing: 2) {
      row(name, TodayFormat.duration(summary.agentHours))
      Text("\(active) active · \(sessions) sessions · \(waits) needed you · \(median) median answer")
        .font(.hanken(.caption))
        .foregroundStyle(ink.secondary)
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("today-machine-\(id)")
  }

  private func heading(_ title: String) -> some View {
    Text(title).font(.hanken(.caption, weight: .bold)).foregroundStyle(ink.secondary)
      .accessibilityAddTraits(.isHeader)
  }

  private func row(_ name: String, _ value: String) -> some View {
    LabeledContent { Text(verbatim: value).monospacedDigit() } label: { Text(verbatim: name) }
      .foregroundStyle(ink.primary)
      .accessibilityElement(children: .combine)
  }
}

/// Title first, icon after: "2 machines ›".
struct TrailingIconLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 3) {
      configuration.title
      configuration.icon
        .imageScale(.small)
    }
  }
}
