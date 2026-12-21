import SwiftUI
import TamokClient
import TamokProtocol

/// Observe only this session. Older hosts and sessions without a readable process take up no space.
/// When dev servers listen on TCP ports (`TAM-245`), compact tappable chips appear below CPU & memory;
/// when no ports are listening, layout stays pixel-identical to baseline.
struct SessionResourceLine: View {
  let entry: SessionResourceEntry
  @Environment(\.locale) private var locale
  @Environment(AppModel.self) private var appModel: AppModel?
  @State private var selectedPort: ListeningPort?

  var body: some View {
    if let usage = entry.usage, usage.processes > usage.unreadable {
      let ports = usage.listeningPorts ?? []
      if ports.isEmpty {
        metricsLine(usage)
      } else {
        VStack(spacing: 4) {
          metricsLine(usage)
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
              ForEach(ports, id: \.self) { port in
                Button {
                  selectedPort = port
                } label: {
                  Text(verbatim: ResourceText.portLabel(port))
                    .font(.mono(.caption2, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Palette.card, in: Capsule())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "Port \(ResourceText.portDetail(port))"))
                .accessibilityIdentifier("session-port-\(port.port)")
              }
            }
            .padding(.horizontal, 12)
          }
          .padding(.bottom, 4)
        }
        .sheet(item: $selectedPort) { port in
          let resolved = resolveHost()
          PortForwardSheet(
            port: port,
            hostName: resolved?.host.name ?? "Mac",
            hostEndpoint: resolved?.host.record?.endpoint,
            tunnelEndpoint: resolved?.host.record.map(PortForwardEndpoint.init(record:)),
            sessionId: resolved?.sessionId ?? "",
            writeGate: resolved?.host.store.writeGate
          )
        }
      }
    }
  }

  private func metricsLine(_ usage: SessionResourceUsage) -> some View {
    let cpu = usage.cpuPercent.map(ResourceText.cpu) ?? ResourceText.unknownCPU
    let memory = ResourceText.memory(usage.memoryBytes, locale: locale)
    let partial = usage.unreadable > 0 ? " · Partial" : ""
    return ViewThatFits(in: .horizontal) {
      Text(verbatim: "CPU \(cpu) · Memory \(memory)\(partial)").fixedSize()
      VStack(spacing: 0) {
        Text(verbatim: "CPU \(cpu)")
        Text(verbatim: "Memory \(memory)")
        if usage.unreadable > 0 {
          Text("Partial")
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .font(.hanken(.caption).monospacedDigit())
    .foregroundStyle(Palette.inkSecondary)
    .multilineTextAlignment(.center)
    .fixedSize(horizontal: false, vertical: true)
    .padding(.horizontal, 12)
    .padding(.bottom, 4)
    .accessibilityLabel(Text(verbatim: ResourceText.spoken(usage, locale: locale)))
    .accessibilityIdentifier("session-resources")
  }

  private func resolveHost() -> (host: HostLink, sessionId: String)? {
    guard let hosts = appModel?.hosts else { return nil }
    for host in hosts {
      if let id = host.store.resources.sessionId(for: entry) {
        return (host, id)
      }
    }
    return nil
  }
}
