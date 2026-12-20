import Foundation
import Observation
import TamokClient
import TamokProtocol

/// The onboarding's steps, in order (TAM-50).
nonisolated enum OnboardingStep: Int, CaseIterable, Sendable {
  case welcome
  case install
  case pair
  case notifications
  case tools
  case today
  case njunis

  var id: String {
    switch self {
    case .welcome: "welcome"
    case .install: "install"
    case .pair: "pair"
    case .notifications: "notifications"
    case .tools: "tools"
    case .today: "today"
    case .njunis: "njunis"
    }
  }
}

/// The onboarding's own state: the step, the Mac's address and whether tamok-host answers there, and the
/// pairing code. Pairing itself is `AppModel.pair`; settings go through `HostSettingsModel`.
@Observable
final class OnboardingModel {
  /// Whether tamok-host answers at the typed address ("waiting for your Mac…").
  enum Reachability: Equatable {
    /// Nothing typed yet, or not a valid address.
    case idle
    case waiting
    case reachable
  }

  /// UI tests (Debug): `-TamokOnboardingDemo YES` finds and pairs with the in-app demo host instead of a Mac.
  static let demoKey = "TamokOnboardingDemo"
  static let pollInterval: Duration = .seconds(2)

  private(set) var step: OnboardingStep
  let start: OnboardingStep
  var hostInput = "" {
    didSet {
      if hostInput != oldValue {
        restartWaiting()
      }
    }
  }

  var code = ""
  private(set) var reachability: Reachability = .idle
  private let check: @Sendable (HostEndpoint) async -> Bool
  let usesDemoHost: Bool
  private var waitTask: Task<Void, Never>?

  init(
    start: OnboardingStep = .welcome,
    usesDemoHost: Bool = OnboardingModel.demoFromDefaults(),
    check: @escaping @Sendable (HostEndpoint) async -> Bool = { await HostHealthCheck().isReachable($0) }
  ) {
    self.start = start
    step = start
    self.usesDemoHost = usesDemoHost
    self.check = usesDemoHost ? Self.demoCheck : check
  }

  /// The onboarding's demo Mac answers after a short wait, like a Mac that just started tamok-host.
  @Sendable
  private static func demoCheck(_ endpoint: HostEndpoint) async -> Bool {
    #if DEBUG
      // The UI fixture stays offline until the test enters this host in the address field.
      if let host = ProcessInfo.processInfo.environment["TAMOK_TEST_REACHABLE_DEMO_HOST"] {
        return endpoint.baseURL.host() == host
      }
    #endif
    try? await Task.sleep(for: .seconds(4))
    return true
  }

  static func demoFromDefaults() -> Bool {
    #if DEBUG
      UserDefaults.standard.bool(forKey: demoKey)
    #else
      false
    #endif
  }

  var steps: [OnboardingStep] {
    OnboardingStep.allCases.filter { $0.rawValue >= start.rawValue }
  }

  /// The address as an endpoint, nil while it is not one.
  var endpoint: HostEndpoint? {
    try? HostEndpoint(userInput: hostInput)
  }

  func go(to next: OnboardingStep) {
    step = next
    if next == .install {
      restartWaiting()
    } else {
      waitTask?.cancel()
      waitTask = nil
    }
  }

  func advance() {
    if let next = OnboardingStep(rawValue: step.rawValue + 1) {
      go(to: next)
    }
  }

  func back() {
    if let previous = OnboardingStep(rawValue: step.rawValue - 1), previous.rawValue >= start.rawValue,
       step.rawValue <= OnboardingStep.pair.rawValue
    {
      go(to: previous)
    }
  }

  /// A scanned QR code: both fields from a `tamok://pair` link. False for anything else.
  @discardableResult
  func useScanned(_ text: String) -> Bool {
    guard let link = PairingLink(string: text) else { return false }
    hostInput = link.host
    code = link.code
    return true
  }

  /// Polls `/v1/health` at the typed address every 2 s until it answers, while the install step is shown.
  func restartWaiting() {
    waitTask?.cancel()
    guard step == .install, let endpoint = endpoint ?? (usesDemoHost ? Self.demoEndpoint : nil)
    else {
      reachability = .idle
      return
    }
    reachability = .waiting
    let check = check
    waitTask = Task { [weak self] in
      while !Task.isCancelled {
        if await check(endpoint) {
          self?.reachability = .reachable
          return
        }
        try? await Task.sleep(for: Self.pollInterval)
      }
    }
  }

  func stop() {
    waitTask?.cancel()
    waitTask = nil
  }

  /// Placeholder address for the onboarding's demo (UI tests).
  static let demoEndpoint = try? HostEndpoint(userInput: "https://demo-mac.tailnet.ts.net:8443")
}
