import SwiftUI
import TamokClient
import TamokProtocol

/// The details sit below the pager so a long earnings page never stretches the adjacent Today page.
struct EarningsBreakdownView: View {
  let earnings: Earnings
  let live: Bool
  let ink: GlassCardInk
  @State private var sheet: Detail?

  private enum Detail: String, Identifiable {
    case clients, repositories
    var id: Self {
      self
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if earnings.hoursToday != nil || earnings.hoursWeek != nil {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 16) { hours }
          VStack(alignment: .leading, spacing: 4) { hours }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("earnings-hours")
      }
      if let clients = earnings.perClient, !clients.isEmpty {
        Text("Clients today")
          .font(.hanken(.caption, weight: .semibold))
          .foregroundStyle(ink.secondary)
          .padding(.top, 2)
        ForEach(Array(clients.prefix(2).enumerated()), id: \.offset) { _, client in
          clientRow(client)
        }
        if clients.count > 2 {
          detailButton("More clients", .clients)
        }
      }
      if live, let active = earnings.activeRepos, !active.isEmpty {
        Text("Earning now · \(active.map(\.name).joined(separator: ", "))")
          .font(.hanken(.caption, weight: .semibold))
          .foregroundStyle(ink.accent)
          .lineLimit(2)
          .accessibilityIdentifier("earnings-active-repos")
      }
      if earnings.perRepo != nil || (live && earnings.activeRepos?.isEmpty == false) {
        detailButton("Time per repo", .repositories)
      }
    }
    .font(.hanken(.subheadline))
    .foregroundStyle(ink.primary)
    .sheet(item: $sheet) { detail in
      NavigationStack {
        List {
          if detail == .clients {
            ForEach(Array((earnings.perClient ?? []).enumerated()), id: \.offset) { _, client in
              clientRow(client)
            }
          } else {
            if live, let active = earnings.activeRepos, !active.isEmpty {
              Section("Earning now") {
                ForEach(Array(active.enumerated()), id: \.offset) { _, repo in
                  LabeledContent {
                    Text(verbatim: EarningsFormat.rate(repo.hourlyRate, currency: repo.currency))
                  } label: {
                    Text(verbatim: repo.name)
                    if let client = repo.clientName {
                      Text(verbatim: client)
                    }
                  }
                  .accessibilityElement(children: .combine)
                  .accessibilityIdentifier("earnings-active-\(repo.name)")
                }
              }
            }
            if earnings.hoursToday != nil, let repos = earnings.perRepo {
              repoSection("Today", repos.today)
            }
            if earnings.hoursWeek != nil, let repos = earnings.perRepo {
              repoSection("This week", repos.week)
            }
          }
        }
        .scrollContentBackground(.hidden)
        .pageBackground()
        .foregroundStyle(Palette.ink)
        .navigationTitle(detail == .clients ? "Clients today" : "Time per repo")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .confirmationAction) { Button("Done") { sheet = nil } }
        }
      }
      .font(.hanken(.body))
      .tint(Palette.ink)
      .presentationDetents([.large])
    }
  }

  @ViewBuilder private var hours: some View {
    if let today = earnings.hoursToday {
      Text("\(TodayFormat.duration(today * 3600)) today")
    }
    if let week = earnings.hoursWeek {
      Text("\(TodayFormat.duration(week * 3600)) this week")
    }
  }

  private func clientRow(_ client: Earnings.Client) -> some View {
    LabeledContent {
      VStack(alignment: .trailing, spacing: 1) {
        Text(verbatim: EarningsFormat.amount(client.amount, currency: client.currency))
        if live, let rate = client.currentHourlyRate, rate > 0 {
          Text(verbatim: EarningsFormat.rate(rate, currency: client.currency))
            .font(.mono(.caption, weight: .medium))
        }
      }
      .monospacedDigit()
    } label: {
      Text(verbatim: client.name)
      Text(verbatim: TodayFormat.duration(client.hours * 3600))
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(client.name)
    .accessibilityValue(clientValue(client))
    .accessibilityIdentifier("earnings-client-\(client.name)-\(client.currency)")
  }

  private func clientValue(_ client: Earnings.Client) -> String {
    let amount = EarningsFormat.spoken(client.amount, currency: client.currency)
    let hours = TodayFormat.spokenDuration(client.hours * 3600)
    if live, let rate = client.currentHourlyRate, rate > 0 {
      return "\(amount), \(hours), \(EarningsFormat.spoken(rate, currency: client.currency)) per hour"
    }
    return "\(amount), \(hours)"
  }

  private func detailButton(_ title: String, _ detail: Detail) -> some View {
    Button { sheet = detail } label: {
      Label(title, systemImage: "chevron.right")
        .labelStyle(TrailingIconLabelStyle())
        .font(.hanken(.subheadline, weight: .semibold))
        .padding(.vertical, 5)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("earnings-\(detail.rawValue)")
  }

  private func repoSection(_ title: String, _ repos: [Earnings.Repo]) -> some View {
    Section(title) {
      if repos.isEmpty {
        Text("No tracked time")
      }
      ForEach(Array(repos.enumerated()), id: \.offset) { _, repo in
        LabeledContent {
          VStack(alignment: .trailing) {
            ForEach(repo.amounts.keys.sorted(), id: \.self) { currency in
              if let amount = repo.amounts[currency] {
                Text(verbatim: EarningsFormat.amount(amount, currency: currency))
              }
            }
          }
          .monospacedDigit()
        } label: {
          Text(verbatim: repo.name)
          Text(verbatim: TodayFormat.duration(repo.hours * 3600))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("earnings-repo-\(title)-\(repo.name)")
      }
      .listRowBackground(Palette.card)
    }
  }
}
