import Foundation
import TamokProtocol

/// Reads battery and AC status from Linux `/sys/class/power_supply/*` (TAM-253).
/// Compiled on all platforms so macOS CI tests it against temporary fixture trees too.
public enum LinuxPowerSupply {
  private static let maxSupplies = 32
  private static let maxSysfsBytes = 256

  public static func read(root: String = "/sys/class/power_supply") -> HostPower? {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: root), !names.isEmpty else {
      return nil
    }
    var acOnline: Bool?
    var batteryPercent: Int?
    var batteryCharging: Bool?
    var batteryOnAC: Bool?

    for name in names.sorted().prefix(maxSupplies) {
      let dir = root + "/" + name
      guard let kind = readLine(dir + "/type")?.lowercased() else { continue }
      if kind == "mains" || kind == "usb" || kind == "usb_pd" || kind == "usb_c" {
        if let online = readLine(dir + "/online") {
          acOnline = (acOnline ?? false) || (online == "1")
        }
      } else if kind == "battery" {
        if batteryPercent == nil, let raw = readLine(dir + "/capacity"), let value = Int(raw),
           (0 ... 100).contains(value)
        {
          batteryPercent = value
        }
        if batteryCharging == nil, let status = readLine(dir + "/status")?.lowercased() {
          batteryCharging = status == "charging"
          batteryOnAC = status != "discharging"
        }
      }
    }

    guard let onAC = acOnline ?? batteryOnAC else { return nil }
    return HostPower(onACPower: onAC, batteryPercent: batteryPercent, charging: batteryCharging)
  }

  private static func readLine(_ path: String) -> String? {
    guard let data = LinuxProcessTable.readBoundedFile(path, limit: maxSysfsBytes),
          let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !text.isEmpty
    else { return nil }
    return text
  }
}
