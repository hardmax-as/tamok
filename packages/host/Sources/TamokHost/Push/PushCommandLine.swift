import Foundation
import TamokProtocol

extension TamokCommandLine {
  /// Sends one test alert (with an encrypted preview unless `"pushPreview": false`) to every registered
  /// device (or those in one environment) and prints one line per device: device id, environment, HTTP
  /// status. Runs only when typed by the user.
  static func pushTest(_ environment: PushEnvironment?) async throws -> Int32 {
    let config = try HostConfig.load()
    let devices = DeviceStore(directory: config.dataDirectory)
    if config.pushRelay {
      return await pushTestThroughRelay(config: config, devices: devices, environment: environment)
    }
    let targets = await devices.pushTargets(includePreview: false)
      .filter { environment == nil || $0.environment == environment }
    guard !targets.isEmpty else {
      printError("No paired device has registered a push token\(environment.map { " for \($0.rawValue)" } ?? "").")
      return 1
    }
    let wanted = Set(targets.map(\.environment))
    guard let client = makePushClient(
            config.apns,
            environments: wanted,
            keychain: SystemKeychain(),
            transport: URLSessionPushTransport()
          ),
          let message = PushPayload.testMessage(hostName: config.hostName, preview: config.pushPreview)
    else { return 1 }
    let results = await PushSender(devices: devices, client: client)
      .broadcast(message, collapseID: nil, environments: wanted)
    for result in results {
      print("\(result.deviceId)  \(result.environment.rawValue)  \(result.delivery.summary)")
    }
    return results.contains { $0.delivery == .delivered } ? 0 : 1
  }

  /// Relay mode (TAM-147): the same test alert through the push relay, to every device registered there.
  private static func pushTestThroughRelay(
    config: HostConfig, devices: DeviceStore, environment: PushEnvironment?
  ) async -> Int32 {
    let targets = await devices.relayTargets(origin: config.pushRelayOrigin, includePreview: false)
      .filter { environment == nil || $0.registration.environment == environment }
    guard !targets.isEmpty else {
      printError("No paired device has registered with the push relay yet. Open Tamok on the phone once.")
      return 1
    }
    guard let relay = loadPushRelay(config),
          let message = PushPayload.testMessage(hostName: config.hostName, preview: config.pushPreview)
    else { return 1 }
    let results = await PushSender(devices: devices, client: nil, relay: relay)
      .broadcast(message, collapseID: nil, environments: environment.map { [$0] })
    for result in results {
      print("\(result.deviceId)  \(result.summary)")
    }
    return results.contains { $0.delivery == .delivered } ? 0 : 1
  }

  /// `tamok.preview` sealed with `PushPreviewKey.simulatorTest`, as one line of JSON, for `scripts/sim-push`
  /// (TAM-30). That key is public, so this is only for made-up text in the Simulator; it reads no data.
  static func simulatorPreview(title: String, body: String) -> String? {
    let content = PushPreviewContent(title: title, body: body)
    guard let envelope = PushPreviewCrypto.seal(content, with: .simulatorTest),
          let data = try? WireCoding.wireEncoder().encode(envelope) else { return nil }
    return String(bytes: data, encoding: .utf8)
  }

  /// Loads the APNs keys for `environments` from the Keychain. Prints which ones failed (by service and
  /// account name, never the value). Nil when none could be loaded.
  static func makePushClient(
    _ settings: APNsSettings,
    environments: Set<PushEnvironment>,
    keychain: any KeychainReading, transport: any PushTransport
  ) -> APNsClient? {
    var signers: [PushEnvironment: APNsTokenSigner] = [:]
    for environment in environments.sorted(by: { $0.rawValue < $1.rawValue }) {
      do {
        let credentials = try APNsCredentials.load(environment, settings: settings, keychain: keychain)
        signers[environment] = APNsTokenSigner(credentials: credentials)
      } catch let error as APNsCredentialsError {
        printError("push: \(environment.rawValue): \(error.description)")
      } catch {
        printError("push: \(environment.rawValue): the APNs key could not be loaded")
      }
    }
    guard !signers.isEmpty else { return nil }
    return APNsClient(topic: settings.topic, transport: transport, signers: signers)
  }
}
