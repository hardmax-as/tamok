import AppKit
import SwiftUI
import TamokClient
import Testing

@Suite(.timeLimit(.minutes(5)))
struct AnnouncementSnapshotTests {
  enum Kind: String, CaseIterable { case image, video, live }
  enum Appearance: String, CaseIterable { case light, dark }

  @Test(arguments: Kind.allCases, Appearance.allCases)
  func featureSheet(kind: Kind, appearance: Appearance) throws {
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
    let renderer = ImageRenderer(content: sheet.environment(\.colorScheme, appearance == .dark ? .dark : .light))
    renderer.scale = 2
    let actual = try #require(renderer.cgImage)
    let directory = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "Snapshots/Announcements")
    let file = directory.appending(path: kind.rawValue + "-" + appearance.rawValue + ".png")
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_SNAPSHOTS"] == "1" {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try #require(NSBitmapImageRep(cgImage: actual).representation(using: .png, properties: [:])).write(to: file)
    } else {
      let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
      let reference = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
      try compare(actual, with: reference)
    }
  }

  private func compare(_ image: CGImage, with reference: CGImage) throws {
    try #require(image.width == reference.width && image.height == reference.height)
    let actual = try pixels(image)
    let expected = try pixels(reference)
    // Allow minor rasterisation differences while detecting changes to text or artwork.
    let different = zip(actual, expected).count { abs(Int($0.0) - Int($0.1)) > 12 }
    #expect(Double(different) / Double(actual.count) < 0.001)
  }

  private func pixels(_ image: CGImage) throws -> [UInt8] {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(
      data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
      bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    return Array(UnsafeBufferPointer(start: data, count: image.height * context.bytesPerRow))
  }
}
