import AppKit
import TamokProtocol
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct RepositoryArtworkTests {
  @Test func finderAndBundledArtHaveDistinctFallbacks() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let finder = RepositoryArtwork()
    #expect(await finder.image(at: root.path) == nil)
    let icon = try #require(NSImage(systemSymbolName: "star.fill", accessibilityDescription: nil))
    #expect(NSWorkspace.shared.setIcon(icon, forFile: root.path, options: []))
    #expect(await finder.image(at: root.path) == nil)
    #expect(await RepositoryArtwork().image(at: root.path) != nil)
    #expect(NSWorkspace.shared.setIcon(nil, forFile: root.path, options: []))

    let file = root.appending(path: "icon.png")
    let tiff = try #require(icon.tiffRepresentation)
    let bitmap = try #require(NSBitmapImageRep(data: tiff))
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
    let bundled = RepositoryArtwork()
    let image = try #require(await bundled.image(at: root.path))
    #expect(max(image.width, image.height) <= 32)
    let catalog = root.appending(path: "apps/ios/Arbitrary Product/Assets.xcassets/AppIcon.appiconset")
    try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: file, to: catalog.appending(path: "mountain.png"))
    try Data(#"{"images":[{"filename":"mountain.png"}]}"#.utf8).write(to: catalog.appending(path: "Contents.json"))
    #expect(await RepositoryArtwork().image(at: root.path) != nil)
    try FileManager.default.removeItem(at: catalog)
    #expect(await bundled.image(at: root.path) != nil)
    #expect(await RepositoryArtwork().image(at: root.path) == nil)
  }

  /// A synthetic monorepo keeps its icons only under `apps/<app>/public` and `apps/<app>/assets`.
  @Test func monorepoAppIconsMatchTheHostCandidates() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "monorepo-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root.appending(path: "apps/api/src"), withIntermediateDirectories: true)
    #expect(await RepositoryArtwork().image(at: root.path) == nil)

    let icon = try #require(NSImage(systemSymbolName: "leaf.fill", accessibilityDescription: nil))
    let bitmap = try #require(icon.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    let web = root.appending(path: "apps/web/public/apple-touch-icon-180.png")
    try FileManager.default.createDirectory(at: web.deletingLastPathComponent(), withIntermediateDirectories: true)
    try png.write(to: web)
    try Data("<svg/>".utf8).write(to: root.appending(path: "apps/web/public/favicon.svg"))
    #expect(await RepositoryArtwork().image(at: root.path) != nil)

    try FileManager.default.removeItem(at: web)
    let mobile = root.appending(path: "apps/mobile/assets/icon.png")
    try FileManager.default.createDirectory(at: mobile.deletingLastPathComponent(), withIntermediateDirectories: true)
    try png.write(to: mobile)
    #expect(await RepositoryArtwork().image(at: root.path) != nil)

    let candidates = RepositoryArtwork.candidates(in: root)
    #expect(candidates.prefix(3) == ["AppIcon.icns", "Resources/AppIcon.icns", "src-tauri/icons/icon.icns"])
    #expect(candidates.contains("apps/mobile/assets/icon.png"))
    #expect(candidates.contains("apps/web/public/apple-touch-icon-180.png"))
    #expect(Array(candidates.dropFirst(3)) == RepoLogoCandidates.paths(appNames: ["api", "mobile", "web"]))

    // Singular `app/*` monorepo layout (e.g. `app/web/public/apple-touch-icon.png`).
    try FileManager.default.removeItem(at: mobile)
    let singular = root.appending(path: "app/web/public/apple-touch-icon.png")
    try FileManager.default.createDirectory(at: singular.deletingLastPathComponent(), withIntermediateDirectories: true)
    try png.write(to: singular)
    #expect(await RepositoryArtwork().image(at: root.path) != nil)
    let singularCandidates = RepositoryArtwork.candidates(in: root)
    #expect(singularCandidates.contains("app/web/public/apple-touch-icon.png"))
    #expect(
      Array(singularCandidates.dropFirst(3))
        == RepoLogoCandidates.paths(appNames: ["api", "mobile", "web"], singularAppNames: ["web"])
    )
  }
}
