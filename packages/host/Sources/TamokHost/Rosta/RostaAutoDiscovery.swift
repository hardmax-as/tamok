#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
#if canImport(Security)
  import Security
#endif

/// Auto-discovers a verified signed `tamok-keeper` binary so `tamok-host` observes `<dataDir>/rosta` automatically.
enum RostaAutoDiscovery {
  static func keeperConfig(
    _ environment: [String: String],
    dataDirectory: URL,
    executable: URL?,
    isOn: (String) -> Bool,
    isVerifiedKeeper: (String) -> Bool
  ) -> HostConfig.KeeperObservation? {
    let isolated = environment["TAMOK_KEEPER_ONLY_DIRECTORY"]
    if let directory = isolated ?? environment["TAMOK_KEEPER_DIRECTORY"] {
      return makeObservation(
        directory: directory, only: isolated != nil, startExecutable: environment["TAMOK_KEEPER_EXECUTABLE"],
        environment: environment, isOn: isOn
      )
    }
    guard !isOn("TAMOK_KEEPER_DISABLE"),
          let verifiedKeeper = discoveredKeeperExecutable(
            environment: environment, hostExecutable: executable, isVerifiedKeeper: isVerifiedKeeper
          )
    else { return nil }
    let rostaDirectory = dataDirectory.appendingPathComponent("rosta", isDirectory: true).path
    var observation = makeObservation(
      directory: rostaDirectory, only: false, startExecutable: verifiedKeeper, environment: environment, isOn: isOn,
      defaultManagedSend: true
    )
    observation.extraDirectories = companionRostaDirectories(
      primaryDirectory: rostaDirectory, dataDirectory: dataDirectory, environment: environment
    )
    return observation
  }

  private static func makeObservation(
    directory: String, only: Bool, startExecutable: String?, environment: [String: String], isOn: (String) -> Bool,
    defaultManagedSend: Bool = false
  ) -> HostConfig.KeeperObservation {
    var keeper = HostConfig.KeeperObservation(directory: directory, only: only)
    if let explicit = environment["TAMOK_KEEPER_MANAGED_SEND"], !explicit.isEmpty {
      keeper.managedSend = isOn("TAMOK_KEEPER_MANAGED_SEND")
    } else {
      keeper.managedSend = defaultManagedSend
    }
    keeper.rawKeys = defaultManagedSend && keeper.managedSend
    if let startExecutable, (defaultManagedSend && keeper.managedSend) || isOn("TAMOK_KEEPER_MANAGED_START") {
      let defaultShell = environment["SHELL"].flatMap { ["/bin/zsh", "/bin/bash"].contains($0) ? $0 : nil }
        ?? (FileManager.default.isExecutableFile(atPath: "/bin/zsh") ? "/bin/zsh" : "/bin/bash")
      keeper.start = KeeperStart(
        executable: startExecutable, shell: environment["TAMOK_KEEPER_SHELL"] ?? defaultShell
      )
    }
    keeper.sizeDevices = Set((environment["TAMOK_KEEPER_SIZE_DEVICES"] ?? "").split(separator: ",").map(String.init))
    return keeper
  }

  /// Auto-discovered hosts observe sibling Workspace/standalone Rosta session directories on macOS so sessions
  /// started inside Tamok Workspace remain reachable and controllable from paired phones via the standalone host.
  static func companionRostaDirectories(
    primaryDirectory: String, dataDirectory: URL, environment: [String: String]
  ) -> [String] {
    #if os(macOS)
      // Isolated test/custom TAMOK_DATA_DIR environments must never scan the live user's Application Support folders.
      if let override = environment["TAMOK_DATA_DIR"], !override.isEmpty {
        return []
      }
      let support = dataDirectory.deletingLastPathComponent()
      let workspaceRosta: String
      let standaloneRosta: String
      if dataDirectory.lastPathComponent == "Host",
         support.lastPathComponent == KeeperSigning.workspaceIdentifier
      {
        let appSupport = support.deletingLastPathComponent()
        workspaceRosta = primaryDirectory
        standaloneRosta = appSupport.appendingPathComponent("Tamok/rosta", isDirectory: true).path
      } else {
        workspaceRosta = support
          .appendingPathComponent("\(KeeperSigning.workspaceIdentifier)/Host/rosta", isDirectory: true).path
        standaloneRosta = primaryDirectory
      }
      return [workspaceRosta, standaloneRosta].filter { $0 != primaryDirectory }
    #else
      return []
    #endif
  }

  static func discoveredKeeperExecutable(
    environment: [String: String], hostExecutable: URL?, isVerifiedKeeper: (String) -> Bool
  ) -> String? {
    var candidates: [String] = []
    if let hostExecutable {
      candidates.append(hostExecutable.deletingLastPathComponent().appendingPathComponent("tamok-keeper").path)
    }
    if let home = environment["HOME"], !home.isEmpty, home.hasPrefix("/") {
      candidates.append(
        URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(".local/bin/tamok-keeper").path
      )
    }
    return candidates.first(where: isVerifiedKeeper)
  }

  static func defaultVerifiedKeeper(at path: String) -> Bool {
    #if canImport(Security) && canImport(Darwin)
      guard path.hasPrefix("/") else { return false }
      let url = URL(fileURLWithPath: path)
      var info = stat()
      var binary: SecStaticCode?
      let offline = SecCSFlags.noNetworkAccess
      guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o022 == 0,
            info.st_uid == geteuid() || info.st_uid == 0, access(path, X_OK) == 0,
            let expected = KeeperSigning.requirement(identifier: KeeperSigning.keeperIdentifier),
            SecStaticCodeCreateWithPath(url as CFURL, [], &binary) == errSecSuccess, let binary,
            SecStaticCodeCheckValidity(binary, offline, expected) == errSecSuccess
      else { return false }
      return true
    #else
      return false
    #endif
  }
}
