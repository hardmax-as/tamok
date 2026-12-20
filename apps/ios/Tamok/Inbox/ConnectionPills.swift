import SwiftUI
import TamokClient
import TamokProtocol

/// The connection state of every machine (TAM-55). One machine keeps the full pill (`ConnectionBanner`). Several get
/// one compact pill each, a dot and the name, so the inbox stays tall; a tap opens a sheet with each machine's full
/// pill: latency, power and its own Retry. A dropped machine's compact pill turns red, so it is never missed.
struct ConnectionPills: View {
  let hosts: [HostLink]
  let isDemo: Bool
  @Binding var showsDetails: Bool
  @AppStorage(InboxStorageKey.pinned) private var storedPinned = ""

  var body: some View {
    Group {
      if hosts.count == 1, let host = hosts.first {
        banner(host)
      } else if !hosts.isEmpty {
        // Not a Button: a button would merge the pills into one accessibility element, and each machine's pill must
        // stay readable on its own. Each pill opens the sheet.
        ScrollView(.horizontal) {
          HStack(spacing: 6) {
            ForEach(hosts) { host in
              CompactConnectionPill(host: host, isDemo: isDemo) { showsDetails = true }
            }
          }
        }
        .scrollIndicators(.hidden)
        .scrollDisabled(hosts.count < 3)
        .contentShape(.rect)
        .onTapGesture { showsDetails = true }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("connection-pills")
      }
    }
    .onChange(of: pinnedSyncKey) {
      syncPinnedNotifications(storedPinned)
    }
  }

  /// Changes whenever pins, live host connectivity, or loaded notification preferences update so pins edited
  /// offline sync as soon as the host reconnects and delivers `hostSettings`.
  private var pinnedSyncKey: String {
    let hostState = hosts.map { host in
      let live = host.store.connection.isLive ? "1" : "0"
      let prefs = host.store.hostSettings?.notificationPreferences
      let tier = prefs?.tier.rawValue ?? "nil"
      let pinned = prefs?.pinnedSessionIds?.joined(separator: ",") ?? "nil"
      return "\(host.id):\(live):\(tier):\(pinned)"
    }.joined(separator: "|")
    return "\(storedPinned)#\(hostState)"
  }

  private func syncPinnedNotifications(_ updated: String) {
    for host in hosts where host.store.connection.isLive {
      guard let change = NotificationRulesEditor.pinnedSyncChangeIfNeeded(
        storedPinned: updated,
        hostId: host.id,
        current: host.store.hostSettings?.notificationPreferences
      ) else { continue }
      let client = host.client
      Task { try? await client.updateSettings([change]) }
    }
  }

  @ViewBuilder
  private func banner(_ host: HostLink) -> some View {
    let pill = ConnectionPill.make(
      state: host.store.connection, pairedName: host.name, hostStatus: host.store.hostStatus,
      latency: host.store.latency, isDemo: isDemo, quality: host.store.linkQuality
    )
    if pill.tone == .dropped {
      ConnectionBanner(
        state: host.store.connection,
        hostName: host.name,
        isDemo: isDemo,
        hostStatus: host.store.hostStatus,
        latency: host.store.latency, quality: host.store.linkQuality
      ) {
        let client = host.client
        Task { await client.refresh() }
      }
    } else {
      SingleHostCompactPill(pill: pill) { showsDetails = true }
    }
  }
}

/// Single-line compact host pill for one live/connecting Mac: name, latency, optional low-battery and Keep Awake.
private struct SingleHostCompactPill: View {
  let pill: ConnectionPill
  let open: () -> Void

  var body: some View {
    Button(action: open) {
      HStack(spacing: 6) {
        Circle().fill(ConnectionBanner.color(pill.tone)).frame(width: 7, height: 7)
        LinkQualityMark(quality: pill.quality)
        Text(verbatim: pill.title)
          .font(.hanken(.caption, weight: .semibold))
          .foregroundStyle(Palette.ink)
          .lineLimit(1)
        if let latency = pill.latency {
          Text(verbatim: "· \(latency)")
            .font(.mono(.caption2, weight: .medium))
            .foregroundStyle(Palette.inkSecondary)
        }
        if let power = pill.compactPower {
          HStack(spacing: 2) {
            Text(verbatim: "·")
            if let symbol = pill.compactPowerSymbol {
              Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
            }
            Text(verbatim: power).monospacedDigit()
          }
          .font(.hanken(.caption2, weight: .medium))
          .foregroundStyle(Palette.inkSecondary)
        }
        if pill.keepAwakeActive {
          Image(systemName: "cup.and.saucer.fill")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Palette.inkSecondary)
            .accessibilityHidden(true)
        }
      }
      .lineLimit(1)
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .glassSurface(radius: 14)
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(pill.accessibilityLabel)
    .accessibilityValue(ConnectionBanner.toneName(pill.tone))
    .accessibilityHint("Shows this machine's connection, latency and power.")
    .accessibilityIdentifier("connection-banner")
  }
}

/// One machine in the compact strip: a dot in the pill's tone and the machine's name.
private struct CompactConnectionPill: View {
  let host: HostLink
  let isDemo: Bool
  let open: () -> Void

  var body: some View {
    let pill = ConnectionPill.make(
      state: host.store.connection, pairedName: host.name, hostStatus: host.store.hostStatus,
      latency: host.store.latency, isDemo: isDemo, quality: host.store.linkQuality
    )
    let color = ConnectionBanner.color(pill.tone)
    HStack(spacing: 6) {
      if pill.tone == .dropped {
        Image(systemName: "wifi.slash")
          .font(.system(size: 9, weight: .bold))
          .foregroundStyle(color)
      } else {
        Circle().fill(color).frame(width: 7, height: 7)
      }
      LinkQualityMark(quality: pill.quality)
      Text(verbatim: pill.title)
        .font(.hanken(.caption, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .lineLimit(1)
      if pill.keepAwakeActive {
        Image(systemName: "cup.and.saucer.fill")
          .font(.system(size: 9, weight: .semibold))
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityHidden(true)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background {
      if pill.tone == .dropped {
        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.failed.opacity(0.1))
      }
    }
    .glassSurface(radius: 14)
    .overlay {
      if pill.tone == .dropped {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .strokeBorder(Palette.failed.opacity(0.55), lineWidth: 1.2)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction(.default, open)
    .accessibilityHint("Shows each machine's connection, latency and power.")
    .accessibilityLabel([
      host.name, pill.status, pill.quality.label, pill.keepAwakeActive ? "Keep awake" : nil,
    ].compactMap(\.self).joined(separator: ", "))
    .accessibilityValue(ConnectionBanner.toneName(pill.tone))
    .accessibilityIdentifier("connection-pill-\(host.id)")
  }
}
