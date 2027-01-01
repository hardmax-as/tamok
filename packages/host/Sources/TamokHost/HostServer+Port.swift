import Foundation
import NIOPosix

extension HostServer {
  /// SwiftNIO threads for the client server and the hook server together. Hummingbird's default, the process-wide
  /// `MultiThreadedEventLoopGroup.singleton`, starts one thread per core (15 on an M5 Pro), each with its own stack
  /// and task storage, for a server that sees one phone and a few local hooks: 13 threads and about 1.3 MiB more at
  /// idle. The handlers run in Swift tasks; these threads only move bytes, and hook handlers keep their own queue
  /// (`hookExecutor`).
  static let eventLoopThreads = 2

  /// Runs `body` with its own event loops and shuts them down when it returns or throws, so a server that stopped
  /// leaves no thread behind.
  static func withEventLoops<T>(
    threads: Int = eventLoopThreads,
    _ body: (MultiThreadedEventLoopGroup) async throws -> T
  ) async throws -> T {
    let eventLoops = MultiThreadedEventLoopGroup(numberOfThreads: threads)
    let result: Result<T, any Error>
    do {
      result = try await .success(body(eventLoops))
    } catch {
      result = .failure(error)
    }
    // Closes any channel still open on these loops. Not cancellable, so a cancelled serve still ends its threads.
    try? await eventLoops.shutdownGracefully()
    return try result.get()
  }

  /// Runs until the task is cancelled. `onRunning` gets the bound port (useful with port 0). A remembered port that
  /// another listener took since the last start is given up for any free port; a requested port fails visibly.
  /// Both attempts share one hook lease and one group of event loops. With the lease released between them, the second
  /// attempt sometimes found the lock still taken under load: a process being spawned at that moment can hold a copy
  /// of the descriptor until it runs `exec`.
  public func run(onRunning: @escaping @Sendable (Int) async -> Void = { _ in }) async throws {
    await startModelSchedules()
    try await withHookLease { address in
      try await Self.withEventLoops { eventLoops in
        do {
          try await serve(port: config.port, eventLoops: eventLoops, hookAddress: address, onRunning: onRunning)
        } catch where config.fallsBackToAnyPort && config.port != 0 && Self.isAddressInUse(error) {
          try await serve(port: 0, eventLoops: eventLoops, hookAddress: address, onRunning: onRunning)
        }
      }
    }
  }

  /// One attempt on `port` with its own lease and event loops.
  func serve(port: Int, onRunning: @escaping @Sendable (Int) async -> Void) async throws {
    try await withHookLease { address in
      try await Self.withEventLoops { eventLoops in
        try await serve(port: port, eventLoops: eventLoops, hookAddress: address, onRunning: onRunning)
      }
    }
  }

  /// Holds the hook socket's lock while `body` runs, so no other host for this data directory binds it meanwhile, and
  /// removes the socket before letting go.
  func withHookLease<T>(_ body: (URL) async throws -> T) async throws -> T {
    let address = HookSocket.address(directory: config.dataDirectory)
    let lease = try HookSocket.reserve(address)
    defer {
      unlink(address.path)
      try? lease.close()
    }
    return try await body(address)
  }

  /// The bind failure, as the pinned server library describes it (`HostPortFallbackTests` triggers a real one).
  static func isAddressInUse(_ error: any Error) -> Bool {
    let text = String(describing: error)
    return text.contains("errno: \(EADDRINUSE)") || text.contains("Address already in use")
  }
}
