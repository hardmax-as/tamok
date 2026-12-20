import AppKit
import Foundation

@main
enum TerminalBench {
  @MainActor
  static func main() async {
    setvbuf(stdout, nil, _IOLBF, 0)
    do {
      let options = try Options(Array(CommandLine.arguments.dropFirst()))
      switch options.command {
      case "run":
        let bench = try Bench(options: options)
        let file = try await bench.run()
        print(bench.report.summary)
        print("report: \(file.path)")
        if !options.maxFootprint.isEmpty, bench.report.memory?.failed ?? true {
          FileHandle.standardError
            .write(Data("bench: idle footprint exceeded --max-footprint or could not be verified\n".utf8))
          exit(2)
        }
      case "passive":
        try await passive(options)
      case "manifest":
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try print(String(bytes: encoder.encode(Manifest.current()), encoding: .utf8) ?? "")
      default:
        print(Options.usage)
      }
    } catch {
      FileHandle.standardError.write(Data("bench: \(error)\n".utf8))
      exit(1)
    }
  }

  /// Read-only sampling of an app someone else started. Sends no input and changes nothing.
  @MainActor
  static func passive(_ options: Options) async throws {
    let running = options.pid.flatMap { NSRunningApplication(processIdentifier: $0) }
      ?? options.bundleID.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
    guard let app = running, let bundle = app.bundleURL else { throw BenchError("no such running app") }
    var manifest = Manifest.current()
    manifest.app = try AppIdentity(bundle)
    var report = Report(label: options.label, profile: "passive", manifest: manifest, comparable: manifest.quiet)
    let groups = ProcessGroups(app: app.processIdentifier, tag: nil, bundle: bundle.path)
    report.passive = await Sampler.measure(groups, seconds: options.seconds)
    report.notes.append("Passive sample of a running instance in its user's own state; not a fixture workload.")
    let file = try report.write(to: options.output)
    print(report.summary)
    print("report: \(file.path)")
  }
}
