import AppKit
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct ElvSymbolSnapshotTests {
  private let mac = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  @Test func sidebarSymbolsInBothAppearances() async throws {
    try await withWorkspaceSymbolCatalog { bundle in
      try assertSymbols(bundle)
    }
  }

  private func assertSymbols(_ bundle: Bundle) throws {
    for symbol in ElvSymbol.allCases {
      let image = try #require(bundle.image(forResource: symbol.rawValue))
      #expect(image.withSymbolConfiguration(.init(pointSize: 20, weight: .bold)) != nil)
    }

    for token in ["StatusWorking", "StatusMerged", "StatusChecksPending", "StatusFailed"] {
      #expect(NSColor(named: token, bundle: bundle) != nil)
    }

    for scheme in [ColorScheme.light, .dark] {
      let renderer = ImageRenderer(content: scene(bundle).environment(\.colorScheme, scheme))
      renderer.scale = 2
      let actual = try #require(renderer.cgImage)
      let directory = mac.appending(path: "Snapshots/ElvSymbolSnapshotTests")
      let reference = directory.appending(path: scheme == .light ? "light.png" : "dark.png")
      if !FileManager.default.fileExists(atPath: reference.path) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = try #require(NSBitmapImageRep(cgImage: actual).representation(using: .png, properties: [:]))
        try png.write(to: reference)
        Issue.record("Recorded missing reference at \(reference.path)")
        continue
      }
      let source = try #require(CGImageSourceCreateWithURL(reference as CFURL, nil))
      let expected = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
      #expect(actual.width == expected.width && actual.height == expected.height)
      // `ImageRenderer` rasterises the catalog's custom symbols up to 1/255 apart from one run to the next, and even
      // between renders in one run, most often under load: measured in 1–107 anti-aliased edge pixels in loaded
      // full-suite runs, never more than one level. A hosting view in a window was no steadier (its size depended on
      // the environment). So each channel may differ by at most 2 levels and every pixel must stay within that: a
      // changed glyph, colour or layout moves channels by far more. There is no area tolerance.
      let different = try zip(pixels(actual), pixels(expected)).count { abs(Int($0.0) - Int($0.1)) > 2 }
      #expect(different == 0, "Sidebar symbols differ from \(reference.lastPathComponent) in \(different) channels")
    }
  }

  private func scene(_ bundle: Bundle) -> some View {
    let states: [PullRequestBadge.State?] = [nil, .open, .merged, .closed, .draft, .unknown]
    let checks: [PullRequestBadge.Checks] = [.passing, .pending, .failing, .unknown]
    return VStack(spacing: 12) {
      HStack(spacing: 8) {
        ForEach(states, id: \.self) { state in
          WorktreeBranchMark(badge: state.map { PullRequestBadge(number: 1, state: $0) })
        }
        TabStatusMark(state: .idle)
      }
      HStack(spacing: 8) {
        ForEach(checks, id: \.self) { check in
          WorktreeBranchMark(badge: PullRequestBadge(number: 1, state: .open, checks: check))
        }
      }
      HStack(spacing: 8) {
        ForEach(checks, id: \.self) { check in
          ElvCheckMark(check, bundle: bundle).font(.caption2)
        }
      }
    }
    .environment(\.worktreeSymbolBundle, bundle)
    .environment(\._accessibilityReduceMotion, true)
    .padding(10)
    .background(.background)
  }

  private func pixels(_ image: CGImage) throws -> Data {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(
      data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return try Data(bytes: #require(context.data), count: context.bytesPerRow * context.height)
  }
}

/// SwiftPM's test runner has no app catalog. Render with the resources the installed app uses.
@MainActor
func withWorkspaceSymbolCatalog(_ render: (Bundle) throws -> Void) async throws {
  let fixture = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".bundle")
  let resources = fixture.appending(path: "Contents/Resources")
  defer { try? FileManager.default.removeItem(at: fixture) }
  try await compileWorkspaceAssets(in: resources)
  let info = [
    "CFBundleIdentifier": "local.tamok.elv-tests." + fixture.deletingPathExtension().lastPathComponent,
    "CFBundlePackageType": "BNDL",
  ]
  let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
  try plist.write(to: fixture.appending(path: "Contents/Info.plist"))
  let bundle = try #require(Bundle(url: fixture))
  try render(bundle)
}

@concurrent private func compileWorkspaceAssets(in resources: URL) async throws {
  let compiler = Process()
  compiler.executableURL = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: "build-icon")
  compiler.arguments = [resources.path]
  try compiler.run()
  compiler.waitUntilExit()
  try #require(compiler.terminationStatus == 0)
}
