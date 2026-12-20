import SwiftUI
import TamokClient

/// What the chat's minimalist sync indicator shows: actively fetching, briefly confirmed up to date,
/// calmly live, reconnecting, or offline/unpaired with cached messages.
enum ChatSyncStatus: Equatable, Sendable {
  case hidden
  case syncing
  case upToDate
  case live
  case reconnecting(hasCached: Bool)
  case offline(hasCached: Bool)
  case unauthorized(hasCached: Bool)

  /// True when the compact trailing pill beside the mode switch should render.
  var showsPill: Bool {
    switch self {
    case .syncing, .upToDate, .live: true
    case .hidden, .reconnecting, .offline, .unauthorized: false
    }
  }

  /// True when the slim banner below the mode switch should render.
  var showsBanner: Bool {
    switch self {
    case .reconnecting, .offline, .unauthorized: true
    case .hidden, .syncing, .upToDate, .live: false
    }
  }

  static func resolve(
    connection: ConnectionState,
    transcriptState: TranscriptBook.State,
    isSyncing: Bool,
    showingUpToDate: Bool,
    hasCached: Bool
  ) -> Self {
    switch connection {
    case .offline:
      return .offline(hasCached: hasCached)
    case .unauthorized:
      return .unauthorized(hasCached: hasCached)
    case .reconnecting:
      return .reconnecting(hasCached: hasCached)
    case .connecting:
      return .syncing
    case .idle:
      return hasCached ? .offline(hasCached: true) : .hidden
    case .live:
      break
    }

    switch transcriptState {
    case .unavailable, .partial:
      // `TranscriptProblemBanner` or `TranscriptEmptyState` already explains the error and offers Retry.
      return isSyncing ? .syncing : .hidden
    case .loading:
      return .syncing
    case .loaded:
      if isSyncing {
        return .syncing
      }
      return showingUpToDate ? .upToDate : .live
    }
  }
}

/// Minimalist glass sync pill beside the Chat/Terminal/Changes switch (zero extra height while reading).
/// Tap at any time to check the host for newer messages.
struct SessionModeBar: View {
  let model: SessionDetailModel
  let switcherScroll: SessionSwitcherScroll
  let pageWidth: CGFloat
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    let stackSyncBelow = dynamicTypeSize.isAccessibilitySize || pageWidth < 360
    let onRefresh: () -> Void = { Task { await model.refreshTranscript() } }
    VStack(spacing: 2) {
      SessionModeSwitch(
        mode: Bindable(model).mode, compact: switcherScroll.compact, expand: switcherScroll.expand
      )
      .frame(maxWidth: .infinity)
      .overlay(alignment: .trailing) {
        if model.showsChatSync, !stackSyncBelow {
          ChatSyncPill(status: model.chatSyncStatus, onRefresh: onRefresh)
            .padding(.trailing, 12)
        }
      }
      if model.showsChatSync, stackSyncBelow {
        ChatSyncPill(status: model.chatSyncStatus, onRefresh: onRefresh)
      }
    }
    .padding(.vertical, 4)
  }
}

struct ChatSyncPill: View {
  let status: ChatSyncStatus
  let onRefresh: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

  var body: some View {
    if status.showsPill {
      Button(action: onRefresh) {
        HStack(spacing: 5) {
          leadingMark
          Text(labelText)
            .font(.hanken(.caption2, weight: status == .live ? .medium : .semibold))
            .foregroundStyle(status == .upToDate ? Palette.ink : Palette.inkSecondary)
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .controlGlass(interactive: true)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(.capsule)
      }
      .buttonStyle(.plain)
      .contentTransition(.opacity)
      .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: status)
      .accessibilityElement(children: .ignore)
      .accessibilityAddTraits(.isButton)
      .accessibilityLabel(accessibilityLabel)
      .accessibilityValue(accessibilityValue)
      .accessibilityHint("Double tap to check for new messages.")
      .accessibilityIdentifier("chat-sync-indicator")
    }
  }

  @ViewBuilder private var leadingMark: some View {
    switch status {
    case .syncing:
      if reduceMotion {
        // A still glyph instead of the spinning indicator when the person asked for less motion.
        Image(systemName: "arrow.triangle.2.circlepath")
          .font(.system(size: 9, weight: .bold))
          .foregroundStyle(Palette.inkSecondary)
          .frame(width: 11, height: 11)
      } else {
        ProgressView()
          .controlSize(.mini)
          .scaleEffect(0.75)
          .frame(width: 11, height: 11)
      }
    case .upToDate:
      Image(systemName: "checkmark")
        .font(.system(size: 9, weight: .bold))
        .foregroundStyle(Palette.working)
    case .live:
      if differentiateWithoutColor {
        Image(systemName: "checkmark.circle.fill")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(Palette.working)
      } else {
        Circle()
          .fill(Palette.edgeWorking)
          .frame(width: 6, height: 6)
      }
    case .hidden, .reconnecting, .offline, .unauthorized:
      EmptyView()
    }
  }

  private var labelText: String {
    switch status {
    case .syncing: "Syncing…"
    case .upToDate: "Up to date"
    case .live: "Live"
    case .hidden, .reconnecting, .offline, .unauthorized: ""
    }
  }

  private var accessibilityLabel: String {
    switch status {
    case .syncing: "Syncing chat messages"
    case .upToDate: "Chat up to date"
    case .live: "Chat live"
    case .hidden, .reconnecting, .offline, .unauthorized: ""
    }
  }

  private var accessibilityValue: String {
    switch status {
    case .syncing: "syncing"
    case .upToDate: "up-to-date"
    case .live: "live"
    case .hidden, .reconnecting, .offline, .unauthorized: ""
    }
  }
}

/// Slim banner shown in Chat only when the host link is reconnecting, offline, or requires pairing again,
/// so cached messages are never mistaken for live replies.
struct ChatSyncBanner: View {
  let status: ChatSyncStatus
  let onRetry: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if status.showsBanner {
      HStack(spacing: 10) {
        leadingIcon
        Text(verbatim: message)
          .font(.hanken(.footnote, weight: isDropped ? .semibold : .medium))
          .foregroundStyle(Palette.ink)
          .frame(maxWidth: .infinity, alignment: .leading)
          .lineLimit(2)
        if showsRetry {
          Button("Retry", action: onRetry)
            .buttonStyle(.chip)
            .accessibilityIdentifier("chat-sync-retry")
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 8)
      .background {
        if isDropped {
          RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Palette.failed.opacity(0.1))
        }
      }
      .glassSurface(radius: 14)
      .overlay {
        if isDropped {
          RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Palette.failed.opacity(0.55), lineWidth: 1.2)
        }
      }
      .padding(.horizontal, 16)
      .padding(.bottom, 6)
      .accessibilityElement(children: .contain)
      .accessibilityValue(accessibilityValue)
      .accessibilityIdentifier("chat-sync-banner")
    }
  }

  private var isDropped: Bool {
    switch status {
    case .offline, .unauthorized: true
    case .hidden, .syncing, .upToDate, .live, .reconnecting: false
    }
  }

  private var showsRetry: Bool {
    switch status {
    case .reconnecting, .offline: true
    case .hidden, .syncing, .upToDate, .live, .unauthorized: false
    }
  }

  @ViewBuilder private var leadingIcon: some View {
    switch status {
    case .reconnecting:
      if reduceMotion {
        Image(systemName: "arrow.triangle.2.circlepath")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityHidden(true)
      } else {
        ProgressView()
          .controlSize(.mini)
          .accessibilityHidden(true)
      }
    case .offline:
      Image(systemName: "wifi.slash")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Palette.failed)
        .accessibilityHidden(true)
    case .unauthorized:
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Palette.failed)
        .accessibilityHidden(true)
    case .hidden, .syncing, .upToDate, .live:
      EmptyView()
    }
  }

  private var message: String {
    switch status {
    case let .reconnecting(hasCached):
      hasCached ? "Reconnecting… · cached" : "Reconnecting…"
    case let .offline(hasCached):
      hasCached ? "Offline · cached" : "Offline"
    case let .unauthorized(hasCached):
      hasCached ? "Pair again to sync · cached" : "Pair again to sync"
    case .hidden, .syncing, .upToDate, .live:
      ""
    }
  }

  private var accessibilityValue: String {
    switch status {
    case .reconnecting: "reconnecting"
    case .offline: "offline"
    case .unauthorized: "unauthorized"
    case .hidden, .syncing, .upToDate, .live: ""
    }
  }
}
