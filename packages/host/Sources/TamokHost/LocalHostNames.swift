#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
#if canImport(SystemConfiguration)
  import SystemConfiguration
#endif

/// The names this Mac answers to, read without a network lookup (TAM-207). `ProcessInfo.hostName` resolves the
/// Mac's addresses through reverse DNS, and on 6 December 2026 that held a bundled host's startup for about 35 s.
public struct LocalHostNames: Sendable {
  /// The user-visible ComputerName ("Alex's MacBook Pro", what `scutil --get ComputerName` prints).
  public var computerName: @Sendable () -> String?
  /// The kernel's hostname, as `gethostname(2)` returns it ("macbook-pro-5.local").
  public var hostName: @Sendable () -> String?
  /// The Bonjour name with `.local` ("MacBook-Pro-5.local"), what `scutil --get LocalHostName` prints plus the domain.
  public var localHostName: @Sendable () -> String?
  /// The name Foundation resolves, through reverse DNS. It can block for half a minute, so only
  /// `HostNameMemory.resolveOnce` calls it, once, off the startup path.
  public var resolvedHostName: @Sendable () -> String?

  public init(
    computerName: @escaping @Sendable () -> String?,
    hostName: @escaping @Sendable () -> String?,
    localHostName: @escaping @Sendable () -> String?,
    resolvedHostName: @escaping @Sendable () -> String? = { nil }
  ) {
    self.computerName = computerName
    self.hostName = hostName
    self.localHostName = localHostName
    self.resolvedHostName = resolvedHostName
  }

  /// configd and the kernel answer at once; neither asks DNS.
  public static let system = LocalHostNames(
    computerName: {
      #if canImport(SystemConfiguration)
        SCDynamicStoreCopyComputerName(nil, nil) as String?
      #else
        nil
      #endif
    },
    hostName: {
      var buffer = [CChar](repeating: 0, count: 256)
      guard gethostname(&buffer, buffer.count) == 0 else { return nil }
      return String(bytes: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), encoding: .utf8)
    },
    localHostName: {
      #if canImport(SystemConfiguration)
        (SCDynamicStoreCopyLocalHostName(nil) as String?).map { $0 + ".local" }
      #else
        nil
      #endif
    },
    resolvedHostName: { ProcessInfo.processInfo.hostName }
  )

  /// Every non-empty name the machine-name readers give, for matching a title or a `file://` host.
  public func all() -> [String] {
    var seen: [String] = []
    for name in [hostName(), localHostName()].compactMap(\.self) where !name.isEmpty && !seen.contains(name) {
      seen.append(name)
    }
    return seen
  }
}

/// The label a host without a ComputerName showed before TAM-207: Foundation's resolved name without `.local`. It is
/// resolved once, in the background, and kept in the data directory, so a paired device keeps seeing that label
/// without any later start waiting on reverse DNS.
public struct HostNameMemory: Sendable {
  public let file: URL

  public init(directory: URL) {
    file = directory.appendingPathComponent("resolved-host-name")
  }

  public func read() -> String? {
    guard let data = try? Data(contentsOf: file), data.count <= 256,
          let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !text.isEmpty, text.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
    return String(text.prefix(64))
  }

  /// `resolveOnce` on the global executor, never on the caller's actor: the lookup can block for half a minute.
  @concurrent
  public func resolveInBackground(names: LocalHostNames = .system) async -> String? {
    resolveOnce(names: names)
  }

  /// Resolves and saves the label once. Nil when it was already saved or nothing resolves.
  public func resolveOnce(names: LocalHostNames = .system) -> String? {
    guard read() == nil, let resolved = names.resolvedHostName()?.trimmingCharacters(in: .whitespacesAndNewlines),
          !resolved.isEmpty else { return nil }
    let label = HostConfig.preferredHostName(computerName: nil, hostName: resolved)
    try? SecureFile.write(Data(label.utf8), to: file)
    return label
  }
}
