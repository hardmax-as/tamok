import SwiftUI
import TamokClient
import UIKit

/// Retry on one machine. The connection reports its own attempts (`HostStore.attempt`); this adds the tap, so the
/// screen answers at once and stays readable when an attempt fails within milliseconds.
@Observable
final class ConnectionRetry {
  private var requestedAt: Date?
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private let store: HostStore
  @ObservationIgnored private let shownFor: Duration
  @ObservationIgnored private let connect: () async -> Void

  /// `shownFor`: the shortest time a tap shows as "Connecting…".
  init(store: HostStore, shownFor: Duration = .milliseconds(700), connect: @escaping () async -> Void) {
    self.store = store
    self.shownFor = shownFor
    self.connect = connect
  }

  /// What the views show: the connection's attempt, or the tapped one until the connection reports it.
  var attempt: ConnectionAttempt {
    guard let requestedAt, !store.connection.isLive, !store.attempt.isRunning else { return store.attempt }
    return .running(since: requestedAt, lastFailure: store.attempt.failure)
  }

  /// Starts an attempt. Does nothing while one runs, unless it has become slow.
  func tap() {
    let now = Date()
    guard !attempt.isRunning || attempt.isSlow(at: now) else { return }
    requestedAt = now
    task?.cancel()
    task = Task {
      await connect()
      try? await Task.sleep(for: shownFor)
      while !Task.isCancelled, store.attempt.isRunning {
        try? await Task.sleep(for: .milliseconds(100))
      }
      guard !Task.isCancelled else { return }
      requestedAt = nil
      AccessibilityNotification.Announcement(result).post()
    }
  }

  /// VoiceOver's answer to the tap. Attempts that start by themselves stay silent.
  private var result: String {
    if store.connection.isLive {
      return "Connected."
    }
    return ["Can't connect.", store.attempt.failure, store.attempt.nextStep(at: Date())]
      .compactMap(\.self).joined(separator: " ")
  }
}

/// "Retry", or "Connecting…" with a spinner while an attempt runs. The caller picks the button style.
struct ConnectionRetryButton: View {
  let isConnecting: Bool
  var tint = Palette.ink
  let action: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button {
      guard !isConnecting else { return }
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      action()
    } label: {
      HStack(spacing: 6) {
        if isConnecting {
          if reduceMotion {
            Image(systemName: "arrow.triangle.2.circlepath")
          } else {
            ProgressView().controlSize(.small).tint(tint)
          }
        }
        Text(isConnecting ? "Connecting…" : "Retry")
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(isConnecting ? "Connecting" : "Retry")
    .accessibilityAddTraits(.isButton)
  }
}

extension EnvironmentValues {
  /// A fixed time for the countdown in snapshot tests.
  @Entry var connectionNow: Date?
}

/// Passes the time to `content`, every second while a countdown or "taking longer than usual" depends on it.
struct ConnectionClock<Content: View>: View {
  let ticking: Bool
  @ViewBuilder let content: (Date) -> Content
  @Environment(\.connectionNow) private var fixed

  var body: some View {
    PeriodicRefresh(interval: 1, active: ticking && fixed == nil) { now in
      content(fixed ?? now)
    }
  }
}

extension HostLink {
  func pill(isDemo: Bool, now: Date = Date()) -> ConnectionPill {
    ConnectionPill.make(
      state: store.connection, pairedName: name, hostStatus: store.hostStatus, latency: store.latency,
      isDemo: isDemo, quality: store.linkQuality, attempt: retry.attempt, now: now
    )
  }
}
