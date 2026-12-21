import Foundation
import TamokProtocol
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
#if os(macOS)
  import CoreServices
  import Security
#endif

public extension NjunisInstaller {
  /// Production installer bound to this host's environment and data directory.
  static func live(
    dataDirectory: URL,
    location: NjunisLocation = .resolve(),
    enableIntegration: (@Sendable () async throws -> Void)? = nil,
    isIntegrationEnabled: (@Sendable () async -> Bool)? = nil
  ) -> NjunisInstaller {
    let defaultEnable: @Sendable () async throws -> Void = {
      try HostSettingsFile.write(
        [SettingChange(key: HostSettingKey.njunisEnabled, value: .bool(true))],
        directory: dataDirectory
      )
    }
    let defaultIsEnabled: @Sendable () async -> Bool = {
      (try? HostSettingsFile.read(directory: dataDirectory))?.njunis?.enabled == true
    }

    return NjunisInstaller(dependencies: Dependencies(
      platformSupport: Self.livePlatformSupport,
      currentOSVersion: Self.liveOSVersion,
      architecture: Self.liveArchitecture,
      findInstalledApp: Self.liveFindInstalledApp,
      probeHealthz: { await Self.probeHealthz(location: location) },
      fetchManifest: Self.liveFetchManifest,
      downloadArchive: Self.liveDownloadArchive,
      verifyAndInstallDMG: Self.liveVerifyAndInstallDMG,
      openSetupCapture: Self.liveOpenSetupCapture,
      enableIntegration: enableIntegration ?? defaultEnable,
      isIntegrationEnabled: isIntegrationEnabled ?? defaultIsEnabled
    ))
  }

  /// Fixture-mode installer that simulates the complete verified flow without touching disk or network.
  static func fixture(
    enableIntegration: @escaping @Sendable () async throws -> Void,
    isIntegrationEnabled: @escaping @Sendable () async -> Bool
  ) -> NjunisInstaller {
    NjunisInstaller(dependencies: Dependencies(
      platformSupport: { PlatformSupport(supported: true) },
      currentOSVersion: { "26.0.0" },
      architecture: { "arm64" },
      findInstalledApp: { URL(filePath: "/Applications/Njunis.app") },
      probeHealthz: {
        NjunisHealthzResponse(
          apiVersion: 1,
          version: "1.5.0",
          capture: NjunisCaptureStatus(claudeHooks: .installed, codex: true, cursorHooks: .absent, antigravity: true)
        )
      },
      fetchManifest: { _ in Data() },
      downloadArchive: { _, size, _ in (size, String(repeating: "0", count: 64)) },
      verifyAndInstallDMG: { _, onInstalling in
        await onInstalling()
        return URL(filePath: "/Applications/Njunis.app")
      },
      openSetupCapture: {},
      enableIntegration: enableIntegration,
      isIntegrationEnabled: isIntegrationEnabled
    ))
  }

  /// Unauthenticated loopback probe of `GET http://127.0.0.1:<port>/healthz` (with fallback to 41920).
  static func probeHealthz(location: NjunisLocation = .resolve()) async -> NjunisHealthzResponse? {
    var urls = [location.baseURL.appending(path: "healthz")]
    if let fallback = URL(string: "http://127.0.0.1:\(NjunisLocation.defaultPort)/healthz"),
       fallback != urls[0]
    {
      urls.append(fallback)
    }
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 1.5
    config.timeoutIntervalForResource = 2.0
    config.httpCookieStorage = nil
    config.urlCache = nil
    config.connectionProxyDictionary = [:]
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }

    for url in urls {
      var request = URLRequest(url: url, timeoutInterval: 1.5)
      request.httpMethod = "GET"
      request.setValue("application/json", forHTTPHeaderField: "Accept")
      guard let (data, response) = try? await session.data(for: request),
            let http = response as? HTTPURLResponse,
            http.statusCode == 200,
            data.count <= NjunisInstallConstants.maxHealthzBytes,
            let parsed = try? JSONDecoder().decode(NjunisHealthzResponse.self, from: data)
      else { continue }
      return parsed
    }
    return nil
  }

  private static func livePlatformSupport() -> PlatformSupport {
    #if os(macOS)
      #if arch(arm64)
        PlatformSupport(supported: true)
      #else
        PlatformSupport(supported: false, reason: "Njunis requires a Mac with Apple silicon.")
      #endif
    #else
      PlatformSupport(supported: false, reason: "Njunis is available for macOS (Apple silicon).")
    #endif
  }

  private static func liveOSVersion() -> String {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
  }

  private static func liveArchitecture() -> String {
    #if arch(arm64)
      "arm64"
    #elseif arch(x86_64)
      "x86_64"
    #else
      "unknown"
    #endif
  }

  private static func liveFindInstalledApp() -> URL? {
    #if os(macOS)
      let fm = FileManager.default
      let preferred = [
        URL(filePath: "/Applications/Njunis.app"),
        fm.homeDirectoryForCurrentUser.appending(path: "Applications/Njunis.app"),
      ]
      for candidate in preferred where isValidBundleDirectory(candidate, fileManager: fm) {
        return candidate
      }
      guard let cfURLs = LSCopyApplicationURLsForBundleIdentifier(
        NjunisInstallConstants.bundleIdentifier as CFString, nil
      )?.takeRetainedValue() as? [URL] else { return nil }
      return cfURLs.first { url in
        let path = url.path
        return !path.contains("/.Trash/") && !path.hasPrefix("/Volumes/")
          && isValidBundleDirectory(url, fileManager: fm)
      }
    #else
      return nil
    #endif
  }

  private static func isValidBundleDirectory(_ url: URL, fileManager: FileManager) -> Bool {
    var isDir: ObjCBool = false
    guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return false }
    return fileManager.fileExists(atPath: url.appending(path: "Contents/Info.plist").path)
  }

  private static func liveVerifyAndInstallDMG(
    _ dmgURL: URL,
    onInstalling: @escaping @Sendable () async -> Void
  ) async throws -> URL {
    #if os(macOS)
      let fm = FileManager.default
      let mountRoot = dmgURL.deletingLastPathComponent().appending(path: "mnt", directoryHint: .isDirectory)
      try fm.createDirectory(at: mountRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let attach = try await runProcess(
        "/usr/bin/hdiutil",
        arguments: [
          "attach", "-nobrowse", "-readonly", "-noverify", "-noautoopen", "-plist",
          "-mountrandom", mountRoot.path, dmgURL.path,
        ]
      )
      guard attach.status == 0, let mount = parseHdiutilMount(attach.stdout) else {
        throw NjunisInstallError.mountFailed
      }
      defer { _ = try? await runProcess("/usr/bin/hdiutil", arguments: ["detach", "-force", mount.device]) }
      let appURL = URL(filePath: mount.mountPoint).appending(path: "Njunis.app", directoryHint: .isDirectory)
      guard let attrs = try? fm.attributesOfItem(atPath: appURL.path),
            (attrs[.type] as? FileAttributeType) == .typeDirectory
      else { throw NjunisInstallError.appBundleMissing }
      try await verifyMountedAppSignatureAndNotarization(at: appURL)
      await onInstalling()
      return try await copyVerifiedAppToApplications(from: appURL, fileManager: fm)
    #else
      throw NjunisInstallError.mountFailed
    #endif
  }

  private static func liveOpenSetupCapture() async throws {
    #if os(macOS)
      let result = try await runProcess("/usr/bin/open", arguments: [NjunisInstallConstants.setupCaptureURLString])
      guard result.status == 0 else { throw NjunisInstallError.openSetupFailed }
    #else
      throw NjunisInstallError.openSetupFailed
    #endif
  }

  #if os(macOS)
    static func parseHdiutilMount(_ plistData: Data) -> (device: String, mountPoint: String)? {
      guard let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
            let entities = plist["system-entities"] as? [[String: Any]]
      else { return nil }
      for entity in entities {
        if let mountPoint = entity["mount-point"] as? String,
           let device = entity["dev-entry"] as? String,
           !mountPoint.isEmpty, !device.isEmpty
        {
          return (device, mountPoint)
        }
      }
      return nil
    }

    private static func verifyMountedAppSignatureAndNotarization(at appURL: URL) async throws {
      var staticCode: SecStaticCode?
      let createStatus = SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode)
      guard createStatus == errSecSuccess, let code = staticCode else {
        throw NjunisInstallError.signatureInvalid("code object status \(createStatus)")
      }
      var requirement: SecRequirement?
      let reqStatus = SecRequirementCreateWithString(
        NjunisInstallConstants.codeRequirement as CFString, [], &requirement
      )
      guard reqStatus == errSecSuccess, let req = requirement else {
        throw NjunisInstallError.signatureInvalid("requirement status \(reqStatus)")
      }
      let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
      let validityStatus = SecStaticCodeCheckValidity(code, flags, req)
      guard validityStatus == errSecSuccess else {
        throw NjunisInstallError.signatureInvalid("validity status \(validityStatus)")
      }
      var infoDict: CFDictionary?
      let infoStatus = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &infoDict)
      guard infoStatus == errSecSuccess, let info = infoDict as? [String: Any] else {
        throw NjunisInstallError.signatureInvalid("signing info status \(infoStatus)")
      }
      let bundleID = info[kSecCodeInfoIdentifier as String] as? String
      let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
      guard bundleID == NjunisInstallConstants.bundleIdentifier else {
        throw NjunisInstallError.signatureInvalid("unexpected bundle id \(bundleID ?? "nil")")
      }
      guard teamID == NjunisInstallConstants.teamIdentifier else {
        throw NjunisInstallError.signatureInvalid("unexpected team id \(teamID ?? "nil")")
      }
      let spctl = try await runProcess("/usr/sbin/spctl", arguments: ["--assess", "--type", "execute", appURL.path])
      guard spctl.status == 0 else { throw NjunisInstallError.notarizationFailed }
    }

    private static func copyVerifiedAppToApplications(
      from sourceApp: URL,
      fileManager: FileManager
    ) async throws -> URL {
      let systemApps = URL(filePath: "/Applications", directoryHint: .isDirectory)
      let userApps = fileManager.homeDirectoryForCurrentUser.appending(
        path: "Applications",
        directoryHint: .isDirectory
      )
      let targetDir: URL
      if fileManager.isWritableFile(atPath: systemApps.path) {
        targetDir = systemApps
      } else {
        try fileManager.createDirectory(at: userApps, withIntermediateDirectories: true)
        targetDir = userApps
      }
      let destination = targetDir.appending(path: "Njunis.app", directoryHint: .isDirectory)
      let staging = targetDir.appending(
        path: ".Njunis.app.tamok-staging-\(UUID().uuidString.lowercased())",
        directoryHint: .isDirectory
      )
      defer { try? fileManager.removeItem(at: staging) }
      let copyResult = try await runProcess("/usr/bin/ditto", arguments: [sourceApp.path, staging.path])
      guard copyResult.status == 0 else {
        throw NjunisInstallError.installCopyFailed("ditto exited \(copyResult.status)")
      }
      if fileManager.fileExists(atPath: destination.path) {
        _ = try fileManager.replaceItemAt(destination, withItemAt: staging)
      } else {
        try fileManager.moveItem(at: staging, to: destination)
      }
      return destination
    }

    /// How long one installer step (hdiutil, spctl, ditto, open) may run. spctl can ask Apple's notarization service
    /// and ditto copies a bundle of up to 250 MB; past this the step fails instead of holding the install forever.
    static let processTimeout = Duration.seconds(300)

    private static func runProcess(
      _ executable: String,
      arguments: [String]
    ) async throws -> (status: Int32, stdout: Data) {
      let result = try await ProcessCommandRunner().run(
        CommandRequest(executable, arguments, timeout: processTimeout, maxOutputBytes: 1 << 20)
      )
      return (result.status, result.stdout)
    }
  #endif
}
