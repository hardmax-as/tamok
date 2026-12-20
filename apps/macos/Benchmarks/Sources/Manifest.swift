import AppKit
import CryptoKit
import Foundation

/// Machine and build facts recorded beside every result.
struct Manifest: Codable {
  let date: String
  let model: String
  let chip: String
  let memoryGiB: Double
  let cores: Int
  let macOS: String
  let displayHz: Double
  let displayPoints: String
  let power: String
  let thermal: String
  let load: [Double]
  let swap: String
  let harnessRevision: String
  var app: AppIdentity?

  /// True when the one-minute load average is below a quarter of the cores.
  var quiet: Bool {
    (load.first ?? 99) < Double(cores) / 4
  }

  @MainActor
  static func current() -> Manifest {
    var loads = [Double](repeating: 0, count: 3)
    getloadavg(&loads, 3)
    let screen = NSScreen.main
    let version = ProcessInfo.processInfo.operatingSystemVersionString
    return Manifest(
      date: ISO8601DateFormatter().string(from: Date()),
      model: sysctl("hw.model"),
      chip: sysctl("machdep.cpu.brand_string"),
      memoryGiB: Double(sysctlInteger("hw.memsize")) / 1_073_741_824,
      cores: ProcessInfo.processInfo.activeProcessorCount,
      macOS: version,
      displayHz: Double(screen?.maximumFramesPerSecond ?? 0),
      displayPoints: screen.map { "\(Int($0.frame.width))×\(Int($0.frame.height)) @\($0.backingScaleFactor)x" } ?? "",
      power: command("/usr/bin/pmset", ["-g", "ps"]).split(separator: "\n").first.map(String.init) ?? "",
      thermal: ["nominal", "fair", "serious", "critical"][ProcessInfo.processInfo.thermalState.rawValue],
      load: loads,
      swap: command("/usr/sbin/sysctl", ["-n", "vm.swapusage"]).trimmingCharacters(in: .whitespacesAndNewlines),
      harnessRevision: ProcessInfo.processInfo.environment["TB_GIT_REVISION"] ?? "unknown"
    )
  }

  private static func sysctl(_ name: String) -> String {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
    var buffer = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "" }
    return String(cString: buffer)
  }

  private static func sysctlInteger(_ name: String) -> UInt64 {
    var value: UInt64 = 0
    var size = MemoryLayout<UInt64>.size
    return sysctlbyname(name, &value, &size, nil, 0) == 0 ? value : 0
  }

  static func command(_ path: String, _ arguments: [String]) -> String {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(filePath: path)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(bytes: data, encoding: .utf8) ?? ""
  }
}

/// The app bundle under test, identified by version and executable hash.
struct AppIdentity: Codable {
  let path: String
  let bundleID: String
  let version: String
  let build: String
  let executableSHA256: String

  init(_ url: URL) throws {
    guard let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier,
          let executable = bundle.executableURL else { throw BenchError("\(url.path) is not an app bundle") }
    path = url.path
    bundleID = identifier
    version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    let data = try Data(contentsOf: executable, options: .mappedIfSafe)
    executableSHA256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
