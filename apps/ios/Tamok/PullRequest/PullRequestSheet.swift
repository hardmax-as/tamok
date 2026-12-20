import SwiftUI
import TamokProtocol

struct PullRequestSheet: View {
  let badge: PullRequestBadge
  var loadDetails: (@MainActor () async throws -> PullRequestBadge?)?
  @State private var details: PullRequestBadge?
  @State private var loading = false
  @State private var unavailable = false

  private var shown: PullRequestBadge {
    details ?? badge
  }

  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        if loading {
          ProgressView("Loading pull request…")
        }
        if unavailable {
          Text("Details are unavailable. Open in GitHub to see the pull request.")
        }
        Section {
          Text(verbatim: shown.title ?? "Pull request #\(shown.number)")
            .font(.hanken(.title3, weight: .bold))
          Text("#\(shown.number) · \(shown.state.rawValue.capitalized)")
            .foregroundStyle(Palette.inkSecondary)
          if let metadata = shown.metadata {
            metadataRows(metadata)
          }
          if let url = safeURL(shown.url) {
            Link("Open in GitHub", destination: url)
              .accessibilityIdentifier("pr-open-github")
          }
        }
        Section("Checks") {
          if let checks = shown.checkRuns, !checks.isEmpty {
            ForEach(Array(checks.enumerated()), id: \.offset) { _, check in
              checkRow(check)
            }
          } else {
            Text("No check details available")
              .foregroundStyle(Palette.inkSecondary)
          }
        }
        if let metadata = shown.metadata, let body = metadata.body, !body.isEmpty {
          Section("Description") {
            PullRequestDescription(bodyText: body, truncated: metadata.bodyTruncated == true)
          }
        }
      }
      .font(.hanken(.body))
      .foregroundStyle(Palette.ink)
      .scrollContentBackground(.hidden)
      .pageBackground()
      .navigationTitle("Pull request #\(shown.number)")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
      .accessibilityIdentifier("pr-sheet")
      .task(id: badge) { await load() }
    }
  }

  private func load() async {
    guard badge.detailsAvailable == true, let loadDetails else { return }
    loading = true
    defer { loading = false }
    do {
      details = try await loadDetails()
      unavailable = details == nil
    } catch {
      unavailable = true
    }
  }

  @ViewBuilder
  private func metadataRows(_ metadata: PullRequestMetadata) -> some View {
    if let author = metadata.author {
      Text(verbatim: "Author: @\(author)").accessibilityIdentifier("pr-author")
    }
    if let base = metadata.baseBranch, let head = metadata.headBranch {
      Text(verbatim: "\(base) ← \(head)")
        .font(.mono(.caption))
        .accessibilityIdentifier("pr-branches")
    }
    if let review = metadata.reviewDecision {
      Text(Self.reviewLabel(review)).accessibilityIdentifier("pr-review")
    }
    if let labels = metadata.labels, !labels.isEmpty {
      Text(verbatim: "Labels: " + labels.joined(separator: ", "))
        .accessibilityIdentifier("pr-labels")
    }
  }

  static func reviewLabel(_ decision: PullRequestMetadata.ReviewDecision) -> String {
    switch decision {
    case .approved: "Approved"
    case .changesRequested: "Changes requested"
    case .reviewRequired: "Review required"
    case .unknown: "Review status unavailable"
    }
  }

  private func checkRow(_ check: PullRequestCICheck) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(verbatim: check.name).font(.mono(.subheadline, weight: .semibold))
      HStack {
        Text(check.state.rawValue.capitalized)
        if let duration = check.durationSeconds, duration.isFinite, duration >= 0, duration < 31_536_000 {
          Text("· \(Int(duration)) s").monospacedDigit()
        }
        Spacer()
        if let url = safeURL(check.url) {
          Link("View check", destination: url)
        }
      }
      .font(.hanken(.caption))
      .foregroundStyle(Palette.inkSecondary)
    }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("ci-check-\(check.name)")
  }

  private func safeURL(_ value: String?) -> URL? {
    guard let value, let url = URL(string: value), url.scheme == "https", url.host != nil,
          url.user == nil, url.password == nil else { return nil }
    return url
  }
}
