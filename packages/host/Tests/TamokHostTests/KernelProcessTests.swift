#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
@testable import TamokHost
import Testing

@Suite(.timeLimit(.minutes(5)))
struct KernelProcessTests {
  /// launchd is owned by root: `proc_pidinfo(PROC_PIDTBSDINFO)` refuses it for a normal user, as it refuses the
  /// setuid-root login inside a terminal app's zmx session. Terminal identity must still read it.
  @Test func readsARootOwnedProcessThatProcPidinfoRefuses() throws {
    #if os(macOS)
      var info = proc_bsdinfo()
      let size = Int32(MemoryLayout.size(ofValue: info))
      if getuid() != 0 {
        #expect(proc_pidinfo(1, PROC_PIDTBSDINFO, 0, &info, size) != size)
      }
    #endif
    let initProcess = try #require(KernelProcess.facts(1))
    #expect(initProcess.startSeconds > 0)
    let entry = ZmxSessionEntry(
      name: "root-owned", pid: 1, clients: 1, created: Date(timeIntervalSince1970: 1_796_000_000),
      cwd: nil, command: "/usr/bin/login", labels: [:], isCurrent: false
    )
    #expect(ZmxProcessIdentity.instance(entry) != nil)
  }

  @Test func matchesTheOwnProcessAndRejectsMissingOnes() throws {
    let own = try #require(KernelProcess.facts(getpid()))
    #expect(own.parent == getppid())
    #if os(macOS)
      var info = proc_bsdinfo()
      let size = Int32(MemoryLayout.size(ofValue: info))
      try #require(proc_pidinfo(getpid(), PROC_PIDTBSDINFO, 0, &info, size) == size)
      #expect(own.startSeconds == info.pbi_start_tvsec && own.startMicros == info.pbi_start_tvusec)
    #else
      #expect(own.startSeconds > 0)
    #endif
    #expect(KernelProcess.facts(0) == nil)
    #expect(KernelProcess.facts(-1) == nil)
  }
}
