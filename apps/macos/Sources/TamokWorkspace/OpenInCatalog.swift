import AppKit
import SwiftUI

/// The Open In apps and their icons (TAM-180). Launch Services can stall for seconds: on 5 December 2026 a
/// coreservicesd fault made every lookup wait out a 5-second timeout, which froze start-up for 35 seconds while
/// views asked for icons. Lookups therefore never run on the main actor. The list and each icon arrive when they are
/// ready, a neutral placeholder stands in until then, and both are kept for the app's lifetime.
@MainActor
@Observable
final class OpenInCatalog {
  typealias AppLookup = @Sendable (String) -> URL?
  typealias IconLookup = @Sendable (URL) -> NSImage?

  /// Empty until the first lookup finishes, so Open In stays disabled for that moment.
  private(set) var apps: [OpenInApp] = []
  /// Icons by application path. A missing icon shows the placeholder.
  private(set) var icons: [String: NSImage] = [:]
  /// The user's remembered default editor ID (`workspace.openIn`), shared live between Settings and the toolbar.
  var preferredAppID: String?
  @ObservationIgnored private let appLookup: AppLookup
  @ObservationIgnored private let iconLookup: IconLookup
  @ObservationIgnored private var loading: Task<Void, Never>?

  init(
    apps appLookup: @escaping AppLookup = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
    icons iconLookup: @escaping IconLookup = { NSWorkspace.shared.icon(forFile: $0.path) }
  ) {
    self.appLookup = appLookup
    self.iconLookup = iconLookup
  }

  /// A fixed list with no lookups, for tests and previews.
  convenience init(fixed apps: [OpenInApp]) {
    self.init(apps: { _ in nil }, icons: { _ in nil })
    self.apps = apps
    loading = Task {}
  }

  /// Starts the lookups once. Later calls change nothing.
  func load() {
    guard loading == nil else { return }
    let appLookup = appLookup
    let iconLookup = iconLookup
    loading = Task { [weak self] in
      let apps = await Self.installed(appLookup)
      guard let self else { return }
      self.apps = apps
      // One task per icon, so a slow answer never holds up the others.
      let lookups = Set(apps.compactMap(\.applicationURL)).filter { icons[$0.path] == nil }.map { url in
        Task { [weak self] in
          let icon = await Self.icon(url, iconLookup)
          self?.icons[url.path] = icon
        }
      }
      for lookup in lookups {
        await lookup.value
      }
    }
  }

  /// Waits for the lookups `load` started, for tests.
  func finishLoading() async {
    await loading?.value
  }

  func icon(for app: OpenInApp) -> NSImage? {
    app.applicationURL.flatMap { icons[$0.path] }
  }

  func preferred(using defaults: UserDefaults?) -> OpenInApp? {
    let remembered = preferredAppID ?? defaults?.string(forKey: OpenInApp.lastChoiceKey)
    return OpenInApp.preferred(in: apps, remembered: remembered)
  }

  func syncPreferred(from defaults: UserDefaults?) {
    if preferredAppID == nil, let stored = defaults?.string(forKey: OpenInApp.lastChoiceKey) {
      preferredAppID = stored
    }
  }

  func setPreferred(_ id: String, defaults: UserDefaults?) {
    preferredAppID = id
    defaults?.set(id, forKey: OpenInApp.lastChoiceKey)
  }

  /// Launch Services blocks its thread while it waits, so lookups run on a GCD queue rather than on Swift's
  /// cooperative threads, which a few stuck lookups could use up.
  private nonisolated static func installed(_ lookup: @escaping AppLookup) async -> [OpenInApp] {
    await withCheckedContinuation { continuation in
      lookups.async { continuation.resume(returning: OpenInApp.installed(lookup: lookup)) }
    }
  }

  /// The image is new and stays with the caller, so it can leave this function although `NSImage` is not Sendable.
  private nonisolated static func icon(_ url: URL, _ lookup: @escaping IconLookup) async -> sending NSImage? {
    await withCheckedContinuation { continuation in
      lookups.async { continuation.resume(returning: lookup(url)) }
    }
  }

  private nonisolated static let lookups = DispatchQueue(
    label: "tamok.open-in.lookups", qos: .userInitiated, attributes: .concurrent
  )
}

extension OpenInApp {
  var applicationURL: URL? {
    guard case let .application(url) = kind else { return nil }
    return url
  }
}

/// An app's icon from the catalog, or a neutral placeholder while Launch Services has not answered.
struct OpenInIcon: View {
  let app: OpenInApp
  let catalog: OpenInCatalog

  var body: some View {
    switch app.kind {
    case .application:
      if let image = catalog.icon(for: app) {
        Image(nsImage: image).resizable().frame(width: 16, height: 16)
      } else {
        Image(systemName: "app.dashed").accessibilityHidden(true)
      }
    case .editorVariable:
      Image(systemName: "chevron.left.forwardslash.chevron.right")
    }
  }
}
