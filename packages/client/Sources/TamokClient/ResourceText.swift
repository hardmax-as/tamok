import Foundation
import TamokProtocol

/// The same percentages, physical-footprint units, and listening port labels on the iPhone and in Workspace.
public nonisolated enum ResourceText {
  public static let unknownCPU = "–"

  public static func cpu(_ percent: Double) -> String {
    "\(Int(percent.rounded()))%"
  }

  public static func memory(_ bytes: UInt64, locale: Locale = .autoupdatingCurrent) -> String {
    memory(bytes, locale: locale, spoken: false)
  }

  public static func spoken(_ usage: SessionResourceUsage, locale: Locale = .autoupdatingCurrent) -> String {
    let cpu = usage.cpuPercent.map { "\(Int($0.rounded())) percent" } ?? "unavailable"
    let partial = usage.unreadable > 0 ? ", partial reading" : ""
    let ports = if let list = usage.listeningPorts, !list.isEmpty {
      ", listening on " + list.map(\.label).joined(separator: ", ")
    } else {
      ""
    }
    return "CPU \(cpu), memory \(memory(usage.memoryBytes, locale: locale, spoken: true))\(partial)\(ports)"
  }

  /// Compact port chip label such as `":3000"`.
  public static func portLabel(_ port: ListeningPort) -> String {
    ":\(port.port)"
  }

  /// Detail label such as `":3000 · node"` when a process name is present.
  public static func portDetail(_ port: ListeningPort) -> String {
    if let name = port.processName, !name.isEmpty {
      return ":\(port.port) · \(name)"
    }
    return ":\(port.port)"
  }

  /// Loopback HTTP URL (`http://127.0.0.1:<port>`) for local ports or forwarded tunnels.
  public static func localURL(port: Int) -> URL? {
    guard PortForwardLimits.validPortRange.contains(port) else { return nil }
    return URL(string: "http://127.0.0.1:\(port)")
  }

  /// Direct tailnet HTTP URL (`http://<tailnet-host>:<port>`) for explicit user copy/open from iOS.
  public static func directTailscaleURL(endpoint: HostEndpoint, port: Int) -> URL? {
    guard PortForwardLimits.validPortRange.contains(port),
          let host = endpoint.baseURL.host(), !host.isEmpty
    else { return nil }
    var components = URLComponents()
    components.scheme = "http"
    components.host = host
    components.port = port
    return components.url
  }

  private static func memory(_ bytes: UInt64, locale: Locale, spoken: Bool) -> String {
    let inGB = bytes >= 1 << 30
    let value = Double(bytes) / (inGB ? 1_073_741_824 : 1_048_576)
    let number = value.formatted(.number.precision(.fractionLength(value < 10 ? 1 : 0)).locale(locale))
    let unit = inGB ? "gigabyte" : "megabyte"
    let spokenUnit = (value * 10).rounded() == 10 ? unit : unit + "s"
    return number + " " + (spoken ? spokenUnit : (inGB ? "GB" : "MB"))
  }
}
