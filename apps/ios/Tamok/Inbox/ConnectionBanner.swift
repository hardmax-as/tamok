import SwiftUI
import TamokClient
import TamokProtocol

/// The connection pill (TAM-21): which Mac, live or not, the round trip and the Mac's power. A dropped
/// host turns the pill red with the time it was lost and a retry, so the phone never silently shows
/// stale state.
struct ConnectionBanner: View {
  let state: ConnectionState
  let hostName: String
  let isDemo: Bool
  var hostStatus: HostStatus?
  var latency: Duration?
  var quality: HostLinkQuality = .unknown
  var attempt: ConnectionAttempt = .none
  /// "connection-banner" for the one machine's pill; per machine in the machines sheet (TAM-55).
  var identifier = "connection-banner"
  let retry: () -> Void
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    ConnectionClock(ticking: attempt.nextStep(at: .now) != nil) { now in
      surface(ConnectionPill.make(
        state: state, pairedName: hostName, hostStatus: hostStatus, latency: latency, isDemo: isDemo,
        quality: quality, attempt: attempt, now: now
      ))
    }
  }

  private func surface(_ pill: ConnectionPill) -> some View {
    // At the accessibility sizes the button goes below the text, which needs the whole width.
    let layout = typeSize.isAccessibilitySize && pill.showsRetry
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
    return layout {
      text(pill)
      if pill.showsRetry {
        ConnectionRetryButton(isConnecting: pill.isConnecting, action: retry)
          .buttonStyle(.chip)
          .accessibilityIdentifier(identifier == "connection-banner" ? "banner-retry" : "\(identifier)-retry")
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 9)
    .background {
      if pill.tone == .dropped {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
          .fill(Palette.failed.opacity(0.1))
      }
    }
    .glassSurface(radius: 18)
    .overlay {
      if pill.tone == .dropped {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
          .strokeBorder(Palette.failed.opacity(0.55), lineWidth: 1.5)
      }
    }
  }

  private func text(_ pill: ConnectionPill) -> some View {
    HStack(spacing: 10) {
      indicator(pill)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: pill.title)
          .font(.hanken(.footnote, weight: .semibold))
          .foregroundStyle(Palette.ink)
          .lineLimit(1)
        details(pill)
        if let note = pill.note {
          Text(note)
            .font(.hanken(.caption))
            .foregroundStyle(Palette.inkSecondary)
            .monospacedDigit()
            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(pill.accessibilityLabel)
      .accessibilityValue(Self.toneName(pill.tone))
      .accessibilityIdentifier(identifier)
      Spacer(minLength: 0)
    }
  }

  private func indicator(_ pill: ConnectionPill) -> some View {
    let color = Self.color(pill.tone)
    return Group {
      if pill.tone == .dropped {
        Image(systemName: "wifi.slash")
          .font(.system(size: 11, weight: .bold))
          .foregroundStyle(color)
          .frame(width: 18, height: 18)
      } else {
        Circle()
          .fill(color)
          .frame(width: 8, height: 8)
          .padding(5)
      }
    }
    .background(color.opacity(0.16), in: .circle)
    .accessibilityHidden(true)
  }

  private func details(_ pill: ConnectionPill) -> some View {
    HStack(spacing: 6) {
      Text(pill.status)
        .foregroundStyle(pill.tone == .dropped ? Palette.failed : Palette.inkSecondary)
      LinkQualityMark(quality: pill.quality)
      if let latency = pill.latency {
        Text(verbatim: "· \(latency)")
          .font(.mono(.caption, weight: .medium))
      }
      if let power = pill.power {
        HStack(spacing: 3) {
          Text(verbatim: "·")
          if let symbol = pill.powerSymbol {
            Image(systemName: symbol)
              .font(.system(size: 10, weight: .semibold))
          }
          Text(verbatim: power)
            .monospacedDigit()
        }
      }
    }
    .font(.hanken(.caption, weight: .medium))
    .foregroundStyle(Palette.inkSecondary)
    .lineLimit(1)
  }

  static func color(_ tone: ConnectionPill.Tone) -> Color {
    switch tone {
    case .live: Palette.edgeWorking
    case .connecting: Palette.needsYou
    case .dropped: Palette.failed
    }
  }

  static func toneName(_ tone: ConnectionPill.Tone) -> String {
    switch tone {
    case .live: "live"
    case .connecting: "connecting"
    case .dropped: "dropped"
    }
  }

  /// One line for Settings: the pill's status without the host details.
  static func title(for state: ConnectionState, isDemo: Bool) -> String {
    ConnectionPill.make(state: state, pairedName: "", hostStatus: nil, latency: nil, isDemo: isDemo).status
  }
}
