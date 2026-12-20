import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct SessionAttachmentSnapshotTests {
  @Test(arguments: TamokSnapshot.Appearance.allCases)
  func chatPreviews(appearance: TamokSnapshot.Appearance) throws {
    let image = FileReference(path: "docs/release/hero.png", kind: .image)
    let note = FileReference(path: "docs/RELEASE.md", kind: .document)
    let data = try #require(SampleAttachment.image().pngData())
    let suite = "attachment-snapshot-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "showPreviewsInChat")
    let strip = FileReferenceStrip(
      references: [image, note], previews: FilePreviewCache(sessionId: "fixture", client: nil), open: { _ in },
      sizes: [note.path: 2048], localFiles: [image.path: PendingAttachment(name: image.name, data: data, isImage: true)]
    )
    .defaultAppStorage(defaults)
    .padding(16)
    .background(Palette.page)
    TamokSnapshot.assert(strip, named: appearance.rawValue, appearance: appearance, height: 208)
  }
}
