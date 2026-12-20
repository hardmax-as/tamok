import Foundation

/// How to tell whether one adapter's tool is installed and running, and how to make its source.
public struct SourceProbe: Sendable {
  public enum Status: Equatable, Sendable {
    /// Installed, running and reachable: register the adapter.
    case active
    /// Not installed or not running.
    case inactive
    /// Running, but it refuses Tamok until the user changes a setting (the reason says which). Tamok never
    /// changes it for the user.
    case needsSetup(String)
  }

  public let id: String
  /// The tool's state. Must only read: no command that could start a server or change a setting.
  public let check: @Sendable () async -> Status
  public let make: @Sendable () -> any SessionSource
  /// How the phone's settings name the tool (TAM-50); the id when nil.
  public let name: String?
  /// True when the tool is on this Mac, running or not. Only reads (a file check). Nil: unknown, so a tool
  /// that is not active is not listed.
  public let isInstalled: (@Sendable () -> Bool)?
  /// One line for a tool that is installed but not running (how to start it). A tool that needs a setting
  /// says which in `Status.needsSetup` instead.
  public let hint: String?

  /// True when the tool's binary exists and its server or socket runs and accepts Tamok.
  public var isActive: @Sendable () async -> Bool {
    let check = check
    return { await check() == .active }
  }

  public init(
    id: String,
    name: String? = nil,
    check: @escaping @Sendable () async -> Status,
    isInstalled: (@Sendable () -> Bool)? = nil,
    hint: String? = nil,
    make: @escaping @Sendable () -> any SessionSource
  ) {
    self.id = id
    self.name = name
    self.check = check
    self.isInstalled = isInstalled
    self.hint = hint
    self.make = make
  }

  public init(
    id: String,
    name: String? = nil,
    isActive: @escaping @Sendable () async -> Bool,
    isInstalled: (@Sendable () -> Bool)? = nil,
    hint: String? = nil,
    make: @escaping @Sendable () -> any SessionSource
  ) {
    self.init(
      id: id, name: name, check: { await isActive() ? .active : .inactive }, isInstalled: isInstalled, hint: hint,
      make: make
    )
  }
}

/// Registers an adapter only while its tool runs, and re-checks on a timer, so starting tmux after the host
/// works and a quit herdr disappears (TAM-46). Logs the active adapters by name only, when they change.
public actor SourceDetector {
  private let registry: SessionRegistry
  private let probes: [SourceProbe]
  private let interval: Duration
  private let log: @Sendable (String) -> Void
  private var active: [String] = []
  private var logged: [String]?
  private var setup: [String: String] = [:]
  private var task: Task<Void, Never>?

  public init(
    registry: SessionRegistry,
    probes: [SourceProbe],
    interval: Duration = .seconds(15),
    log: @escaping @Sendable (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }
  ) {
    self.registry = registry
    self.probes = probes
    self.interval = interval
    self.log = log
  }

  /// Probes every adapter once, adds the newly running ones and removes the stopped ones. Returns the active ids.
  @discardableResult
  public func check() async -> [String] {
    var now: [String] = []
    var needs: [String: String] = [:]
    for probe in probes {
      let status = await probe.check()
      if status == .active {
        now.append(probe.id)
        if !active.contains(probe.id) {
          await registry.add(probe.make())
        }
      } else if active.contains(probe.id) {
        await registry.remove(sourceID: probe.id)
      }
      if case let .needsSetup(reason) = status {
        needs[probe.id] = reason
      }
    }
    active = now
    if logged != now {
      logged = now
      log(now.isEmpty ? "sources: none active" : "sources: active " + now.joined(separator: ", "))
    }
    for (id, reason) in needs.sorted(by: { $0.key < $1.key }) where setup[id] != reason {
      log("sources: \(id) found, \(reason)")
    }
    setup = needs
    return now
  }

  /// Tools that run but wait for a setting the user must change, with the reason (for onboarding, TAM-50).
  public func needingSetup() -> [String: String] {
    setup
  }

  public func start() {
    task?.cancel()
    let interval = interval
    task = Task { [weak self] in
      while !Task.isCancelled {
        await self?.check()
        try? await Task.sleep(for: interval)
      }
    }
  }

  public func stop() {
    task?.cancel()
    task = nil
  }
}

/// Finds a tool's binary without a shell or `$PATH` (a launchd agent's `PATH` is minimal).
public enum ExecutableLocator {
  public static func defaultDirectories() -> [String] {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return [
      "/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/bin",
      "\(home)/.local/bin", "\(home)/.cargo/bin", "\(home)/.nix-profile/bin", "/run/current-system/sw/bin",
    ]
  }

  /// The first executable file named `name` (a plain name, no slashes) in `directories`.
  public static func find(_ name: String, in directories: [String] = defaultDirectories()) -> String? {
    guard !name.isEmpty, !name.contains("/") else { return nil }
    return directories.lazy
      .map { ($0 as NSString).appendingPathComponent(name) }
      .first { FileManager.default.isExecutableFile(atPath: $0) }
  }
}
