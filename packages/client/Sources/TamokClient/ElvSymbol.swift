import SwiftUI
import TamokProtocol

/// Custom monochrome SF Symbols in the two apps' shared Elv asset catalog.
public enum ElvSymbol: String, CaseIterable, Sendable {
  case branch = "elv-pr-none"
  case open = "elv-pr-open"
  case merged = "elv-pr-merged"
  case closed = "elv-pr-closed"
  case draft = "elv-pr-draft"
  case passing = "elv-ci-pass"
  case pending = "elv-ci-pending"
  case failing = "elv-ci-fail"

  public init(pullRequest state: PullRequestBadge.State?) {
    self = switch state {
    case nil: .branch
    case .open, .unknown: .open
    case .merged: .merged
    case .closed: .closed
    case .draft: .draft
    }
  }

  public init?(checks: PullRequestBadge.Checks) {
    switch checks {
    case .passing: self = .passing
    case .pending: self = .pending
    case .failing: self = .failing
    case .unknown: return nil
    }
  }

  public func image(in bundle: Bundle = .main) -> Image {
    Image(decorative: rawValue, bundle: bundle)
  }
}

public struct PullRequestIcon: View {
  let state: PullRequestBadge.State?
  let bundle: Bundle

  public init(state: PullRequestBadge.State?, bundle: Bundle = .main) {
    self.state = state
    self.bundle = bundle
  }

  public var body: some View {
    ElvSymbol(pullRequest: state).image(in: bundle).foregroundStyle(tint)
  }

  private var tint: Color {
    switch state {
    case .open: Color("StatusWorking", bundle: bundle)
    case .merged: Color("StatusMerged", bundle: bundle)
    case nil, .closed, .draft, .unknown: .secondary
    }
  }
}

/// Check outcomes keep their own color even when the associated PR is inactive.
public struct ElvCheckMark: View {
  let checks: PullRequestBadge.Checks
  let bundle: Bundle
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  public init(_ checks: PullRequestBadge.Checks, bundle: Bundle = .main) {
    self.checks = checks
    self.bundle = bundle
  }

  public var body: some View {
    let image = ElvSymbol(checks: checks)?.image(in: bundle) ?? Image(systemName: "questionmark.circle")
    image
      .foregroundStyle(color)
      .symbolEffect(.rotate.wholeSymbol, isActive: checks == .pending && !reduceMotion)
  }

  private var color: Color {
    switch checks {
    case .passing: Color("StatusWorking", bundle: bundle)
    case .pending: Color("StatusChecksPending", bundle: bundle)
    case .failing: Color("StatusFailed", bundle: bundle)
    case .unknown: .secondary
    }
  }
}
