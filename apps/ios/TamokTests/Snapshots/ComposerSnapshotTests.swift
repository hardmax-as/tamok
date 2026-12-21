import Foundation
import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// The composer capsule (TAM-161) at the bottom of the page, in light and dark at the default, xxLarge and
/// accessibility3 Dynamic Type sizes: empty, a draft while the agent works (Stop and Send), compact attachment chips
/// (TAM-155), the live typing pill (TAM-133), and the solid capsule under Reduce Transparency.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct ComposerSnapshotTests {
  enum Case: String, CaseIterable, Sendable {
    case empty
    case working
    case attachments
    case live
  }

  static let terminal = UUID(uuidString: "5E5E5E5E-0000-4000-8000-0000000000C1") ?? UUID()

  @Test(arguments: TamokSnapshot.Appearance.allCases, TamokSnapshot.typeSizes)
  func composer(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    for state in Case.allCases {
      TamokSnapshot.assert(
        Self.scene(Self.model(state)),
        named: "\(state.rawValue)-\(appearance.rawValue)-\(TamokSnapshot.name(size))",
        appearance: appearance,
        size: size,
        height: Self.height(size)
      )
    }
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func reduceTransparencyIsASolidCapsule(appearance: TamokSnapshot.Appearance) {
    TamokSnapshot.assert(
      Self.scene(Self.model(.working)).environment(\._accessibilityReduceTransparency, true),
      named: "reduce-transparency-\(appearance.rawValue)",
      appearance: appearance,
      height: Self.height(.large)
    )
  }

  @Test(arguments: [DynamicTypeSize.large, .accessibility5])
  func trailingControls(size: DynamicTypeSize) {
    for state in ["empty", "text", "working", "working-with-text"] {
      let model = Self.model(state.hasPrefix("working") ? .working : .empty)
      model.draft = state.contains("text") ? "Run the tests" : ""
      TamokSnapshot.assert(
        Self.scene(model), named: "\(state)-\(TamokSnapshot.name(size))",
        appearance: .light, size: size, width: 375, height: size.isAccessibilitySize ? 390 : 180
      )
    }
  }

  /// The expanded layout with a short and a six-line draft, the agent idle and working: only the height differs.
  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func writing(appearance: TamokSnapshot.Appearance) {
    let long = "The parser drops the last key when the file has no newline at the end. Please add a failing test "
      + "first, then fix it in the tokenizer rather than in the reader. Keep the old error text, because "
      + "two scripts match on it. When everything passes, show me the diff before you commit."
    for state in ["idle", "working"] {
      for (length, draft) in [("short", "Run the tests"), ("six-lines", long)] {
        let model = Self.model(.live)
        if state == "working" {
          model.store.apply(.sessionUpdated(seq: 2, session: Self.working(model)))
        }
        model.draft = draft
        TamokSnapshot.assert(
          Self.scene(model), named: "\(state)-\(length)-\(appearance.rawValue)", appearance: appearance, height: 260
        )
      }
    }
  }

  private static func working(_ model: SessionDetailModel) -> SessionSummary {
    var session = model.session ?? SessionSummary(
      id: "s1", title: "", agent: "claude", source: "zmx", cwd: nil, state: .working, statusSource: .hook,
      updatedAt: Date(timeIntervalSince1970: 0), capabilities: []
    )
    session.state = .working
    return session
  }

  @Test func darkPlaceholderAtTheLargestSize() throws {
    TamokSnapshot.assert(
      Self.scene(Self.model(.empty)), named: "empty-dark-ax5",
      appearance: .dark, size: .accessibility5, width: 375, height: 390
    )
    let file = TamokSnapshot.directory
      .appending(path: "ComposerSnapshotTests/darkPlaceholderAtTheLargestSize.empty-dark-ax5.png")
    let reference = try #require(UIImage(contentsOfFile: file.path)?.cgImage)
    // The first line of the AX5 placeholder and its capsule fill, above all control glyphs.
    let line = try #require(reference.cropping(to: CGRect(x: 48, y: 412, width: 390, height: 120)))
    let ratio = try Self.textContrast(in: line)
    #expect(ratio >= 4.5, "Rendered placeholder contrast: \(PaletteContrastTests.format(ratio))")
  }

  private static func textContrast(in image: CGImage) throws -> Double {
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    try pixels.withUnsafeMutableBytes { bytes in
      let context = try #require(CGContext(
        data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ))
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    var counts: [Int: Int] = [:]
    for index in stride(from: 0, to: pixels.count, by: 4) {
      let rgb = Int(pixels[index]) << 16 | Int(pixels[index + 1]) << 8 | Int(pixels[index + 2])
      counts[rgb, default: 0] += 1
    }
    // Solid fill and glyph interiors cover more pixels than the antialiased edges.
    let colors = counts.sorted { $0.value > $1.value }.prefix(2).map { entry in
      PaletteContrastTests.RGB(
        red: Double(entry.key >> 16) / 255,
        green: Double((entry.key >> 8) & 255) / 255,
        blue: Double(entry.key & 255) / 255
      )
    }
    guard colors.count == 2 else { return 1 }
    return PaletteContrastTests.contrast(colors[0], colors[1])
  }

  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func providerWithoutAModelPicker(appearance: TamokSnapshot.Appearance) {
    TamokSnapshot.assert(
      Self.scene(Self.model(.empty, agent: "opencode")), named: appearance.rawValue,
      appearance: appearance, height: Self.height(.large)
    )
  }

  @Test func openCodeShowsTheServerModelOnAReadOnlySession() {
    var row = SessionSummary(
      id: "opencode:sample",
      title: "Sample",
      agent: "opencode",
      source: "opencode",
      cwd: nil,
      state: .idle,
      statusSource: .programStatus,
      updatedAt: Date(timeIntervalSince1970: 0),
      capabilities: [.readTranscript]
    )
    row.model = SessionModel(name: "local/fixture")
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [row]))
    store.setConnection(.live)
    let model = SessionDetailModel(sessionId: row.id, store: store, client: FakeHostClient())
    TamokSnapshot.assert(Self.scene(model), named: "model", appearance: .light, height: 240)
  }

  // MARK: Helpers

  static func height(_ size: DynamicTypeSize) -> CGFloat {
    switch size {
    case .accessibility3: 460
    case .xxLarge: 280
    default: 240
    }
  }

  /// The composer at the bottom of the page, where it floats in the session view. The off-screen renderer draws
  /// no Liquid Glass, so nothing sits behind it here; the UI tests' screenshots show it over a transcript.
  static func scene(_ model: SessionDetailModel) -> some View {
    ZStack(alignment: .bottom) {
      Palette.page
      ComposerView(model: model, openVoice: {})
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
  }

  static func model(_ state: Case, agent: String = "claude") -> SessionDetailModel {
    var capabilities: SessionCapabilities = [.sendText, .sendKeys, .readScreen, .readTranscript]
    if state == .live {
      capabilities.insert(.liveDraft)
    }
    var session = SessionSummary(
      id: "s1", title: "Refactor the config parser", agent: agent, source: "zmx", cwd: "/Users/demo/dev/api",
      state: state == .working ? .working : .idle, statusSource: .hook, updatedAt: Date(timeIntervalSince1970: 0),
      capabilities: capabilities
    )
    if agent == "claude" {
      switch state {
      case .empty: break
      case .attachments: session.model = SessionModel(name: "claude-sonnet-4-6")
      case .working, .live: session.model = SessionModel(name: "claude-opus-5-5", effort: "xhigh")
      }
    }
    session.terminalInstance = terminal
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [session]))
    store.setConnection(.live)
    let model = SessionDetailModel(sessionId: "s1", store: store, client: FakeHostClient())
    switch state {
    case .empty:
      break
    case .working:
      model.draft = "Use pnpm instead, then run the tests again"
    case .attachments:
      model.attachments = [
        PendingAttachment(name: "parser-notes.md", data: Data(repeating: 65, count: 2048), isImage: false),
        PendingAttachment(name: "stack-trace-2026-12-04.txt", data: Data(repeating: 65, count: 512), isImage: false),
      ]
      model.draft = "What causes this?"
    case .live:
      // Short enough for one line at accessibility3: a draft that only just wraps can break either way.
      model.draft = "Check it"
    }
    return model
  }
}
