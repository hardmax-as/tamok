import Foundation

/// The relative paths where a repository usually keeps a small icon (TAM-22). The host's logo finder and
/// the Mac sidebar read the same list, so a monorepo whose icon sits under `apps/<app>/` or `app/<app>/`
/// shows the same logo on the phone and in the workspace.
public enum RepoLogoCandidates {
  /// Most specific first: app icons made for small sizes beat large originals.
  public static let root = [
    "apple-touch-icon.png", "public/apple-touch-icon.png", "public/apple-touch-icon-180.png",
    "static/apple-touch-icon.png", "app/apple-touch-icon.png", "app/apple-icon.png", "app/icon.png",
    "src/app/icon.png", "public/icon-192.png", "public/favicon-96x96.png", "public/logo.png", "public/icon.png",
    "public/favicon.png", "favicon.png", "logo.png", "icon.png", "logo.jpg", "assets/icon.png", "assets/logo.png",
    "assets/images/icon.png", "assets/images/favicon.png", "assets/brand/icon.png", "assets/brand/logo.png",
    ".github/logo.png", "docs/logo.png", "images/logo.png", "public/favicon.ico", "favicon.ico",
  ]

  /// Tried inside each of the first `maxAppDirectories` directories under `apps/` and `app/`.
  public static let app = [
    "public/apple-touch-icon.png", "public/apple-touch-icon-180.png", "static/apple-touch-icon.png",
    "app/apple-icon.png", "app/icon.png", "src/app/icon.png", "public/icon-192.png", "public/favicon-96x96.png",
    "public/logo.png", "public/icon.png", "public/favicon.png", "assets/icon.png", "assets/logo.png",
    "assets/images/icon.png", "assets/images/favicon.png", "public/favicon.ico",
  ]

  /// Mac `.icns` icons at well-known roots (decoded where ImageIO is available).
  public static let mac = ["AppIcon.icns", "Resources/AppIcon.icns", "src-tauri/icons/icon.icns"]

  public static let maxAppDirectories = 8

  /// `apps/<name>` or `app/<name>` directories in a stable order, hidden entries excluded, at most `maxAppDirectories`.
  public static func appDirectories(_ names: [String]) -> [String] {
    Array(names.filter { !$0.hasPrefix(".") }.sorted().prefix(maxAppDirectories))
  }

  /// Every candidate below the repository root: root files first, then each `apps/<name>` and `app/<name>` in turn.
  public static func paths(appNames: [String], singularAppNames: [String] = []) -> [String] {
    let plural = appDirectories(appNames).flatMap { name in app.map { "apps/\(name)/\($0)" } }
    let singular = appDirectories(singularAppNames).flatMap { name in app.map { "app/\(name)/\($0)" } }
    return root + plural + singular
  }
}
