#if os(macOS)
  import Dispatch
  import Foundation
  import Synchronization
  @testable import TamokHost
  import Testing

  /// TAM-159: an agent's permission prompt waits for the hook's reply, so the host answers hooks even while
  /// something else in the process blocks every thread of Swift's cooperative pool.
  @Suite(.serialized, .timeLimit(.minutes(1)))
  struct HookStarvationTests {
    final class Counter: Sendable {
      let value = Atomic(0)
    }

    struct Timed: Sendable {
      let status: Int?
      let bodyIsEmpty: Bool
      let elapsed: Duration
    }

    @Test func hooksAreAnsweredWhileTheCooperativePoolIsBlocked() async throws {
      let host = try await TestHost.start(hookTimeout: .seconds(30), holdWhenUnreachable: false)
      defer { Task { await host.stop() } }
      let socket = HookSocket.address(directory: host.runtime.config.dataDirectory).path
      let permission = try hookFixture("permission-request-bash")
      let event = try hookFixture("post-tool-use")

      // More blockers than cooperative threads, so some cannot even start. Each holds its thread until the
      // client below has its replies, or for `hold` at most.
      let hold = DispatchTime.now() + .seconds(15)
      let release = DispatchSemaphore(value: 0)
      let started = Counter()
      let width = ProcessInfo.processInfo.activeProcessorCount * 2
      let blockers = (0 ..< width).map { _ in
        Task {
          started.value.add(1, ordering: .relaxed)
          Self.block(on: release, until: hold)
        }
      }

      // The client runs on its own serial queue (a thread outside both pools) and measures there, because this
      // test task cannot resume until the blockers let go.
      let (saturated, replies) = await withCheckedContinuation { continuation in
        DispatchQueue(label: "tam-159.client", qos: .userInitiated).async {
          let saturated = Self.waitUntilSaturated(started, width: width)
          let replies = [
            Self.timed { try HookSocket.send(
              socketPath: socket, path: "/hooks/claude/event", headers: ["Origin": "https://x.example"], body: event,
              timeout: 30
            ) },
            Self.timed { try HookSocket.send(
              socketPath: socket, path: "/hooks/claude/permission-request", headers: [:], body: permission, timeout: 30
            ) },
            Self.timed { try HookSocket.send(
              socketPath: socket, path: "/hooks/claude/event", headers: [:], body: event, timeout: 30
            ) },
          ]
          for _ in 0 ..< width {
            release.signal()
          }
          continuation.resume(returning: (saturated, replies))
        }
      }
      for blocker in blockers {
        await blocker.value
      }

      #expect(saturated, "every cooperative thread was blocked while the hooks were posted")
      #expect(replies.map(\.status) == [403, 200, 200])
      #expect(replies[1].bodyIsEmpty) // no phone can answer: the terminal prompt proceeds at once
      // A reply needs milliseconds. Without its own executor it waited for the blockers' 15 s hold.
      for reply in replies {
        #expect(reply.elapsed < .seconds(5), "hook reply took \(reply.elapsed)")
      }
      let session = try #require(await host.runtime.registry.session("hook:abc123"))
      #expect(session.state == .working)
    }

    /// Blocks the calling thread, as synchronous work on the cooperative pool does.
    private static func block(on release: DispatchSemaphore, until hold: DispatchTime) {
      _ = release.wait(timeout: hold)
    }

    /// True once the blockers stop starting while some are still waiting for a cooperative thread.
    private static func waitUntilSaturated(_ started: Counter, width: Int) -> Bool {
      let deadline = ContinuousClock.now + .seconds(10)
      var last = -1
      while ContinuousClock.now < deadline {
        let count = started.value.load(ordering: .relaxed)
        if count > 0, count == last {
          return count < width
        }
        last = count
        usleep(300_000)
      }
      return false
    }

    private static func timed(_ post: () throws -> HookSocket.Reply) -> Timed {
      let start = ContinuousClock.now
      let reply = try? post()
      return Timed(
        status: reply?.status,
        bodyIsEmpty: reply?.body.isEmpty ?? false,
        elapsed: ContinuousClock.now - start
      )
    }
  }
#endif
