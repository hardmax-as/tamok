import SwiftUI
import TamokClient
import Testing

@Suite(.timeLimit(.minutes(5)))
struct AnnouncementSnapshotTests {
  enum Kind: String, CaseIterable { case image, video, live }

  @Test(arguments: Kind.allCases, TamokSnapshot.Appearance.allCases)
  func featureSheet(kind: Kind, appearance: TamokSnapshot.Appearance) throws {
    let page: FeatureAnnouncement
    if kind == .live {
      page = try #require(FeatureAnnouncement.bundled.first { $0.id == "keeper-resume" })
    } else {
      let light = "agent-opencode.png"
      let dark = "agent-shell.png"
      let media: FeatureAnnouncement.Media = kind == .image ? .image(light: light, dark: dark)
        : .video(file: "example.mp4", light: light, dark: dark)
      page = FeatureAnnouncement(
        id: "example-mark", title: "Recognize your agent", paragraphs: [
          "Find OpenCode sessions by their mark.", "The mark follows the appearance of your device.",
        ], media: media, mediaDescription: "Tamok's bundled agent mark."
      )
    }
    let sheet = FeatureAnnouncementSheet(pages: [page], reduceMotion: kind == .video)
    TamokSnapshot.assert(
      sheet, named: "\(kind.rawValue)-\(appearance.rawValue)", appearance: appearance, height: 650
    )
  }
}
