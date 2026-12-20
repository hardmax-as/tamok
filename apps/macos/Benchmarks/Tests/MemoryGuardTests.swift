import Darwin
import Foundation

@main
enum MemoryGuardTests {
  static func main() throws {
    let limits = try Options(["run", "--max-footprint", "0=40,2=80"]).maxFootprint
    precondition(limits == [0: 40, 2: 80])
    for invalid in ["", ",", "0=1,", ",0=1", "0=1,,2=2", "0==1", "=1", "0=", "2=inf", "2=nan", "2=0", "2=-1"] {
      do {
        _ = try Options(["run", "--max-footprint", invalid])
        preconditionFailure("accepted invalid budget '\(invalid)'")
      } catch is BenchError {}
    }

    let good = sample(pid: getpid(), footprints: [30, 50])
    precondition(good.usage.roles["app"]?.footprintMiB == 40)
    precondition(!MemoryCheck([good], limits: [0: 40]).failed)
    precondition(MemoryCheck([good], limits: [0: 39]).failed)
    precondition(MemoryCheck([good], limits: [2: 80]).failed)

    let absent = sample(pid: -1, footprints: [nil, nil])
    let partial = sample(pid: getpid(), footprints: [60, nil])
    for (sample, reads) in [(absent, 0), (partial, 1)] {
      let app = sample.usage.roles["app"]
      precondition(app?.footprintSamples == reads && app?.expectedFootprintSamples == 2)
      precondition(app?.footprintMiB == nil)
      let check = MemoryCheck([sample], limits: [0: 100])
      precondition(check.failed && check.unchecked == [0] && check.line.contains("incomplete"))
      precondition(!MemoryCheck([sample], limits: [:]).failed)
    }
    print("Memory guard passed for complete, over-budget, missing, absent and partially sampled windows.")
  }

  private static func sample(pid: pid_t, footprints: [UInt64?]) -> IdleSample {
    let groups = ProcessGroups(app: pid, tag: nil, bundle: nil)
    var window = Sampler.begin(groups)
    for footprint in footprints {
      Sampler.sampleMemory(&window) { sampledPID in
        guard pid != -1, sampledPID == pid else { return Usage.read(sampledPID) }
        return footprint.map { Usage(footprint: $0 * 1_048_576) }
      }
    }
    return IdleSample(tabs: 0, usage: Sampler.finish(window))
  }
}
