import AVKit
import ImageIO
import SwiftUI
import TamokProtocol

struct AnnouncementMedia: View {
  let page: FeatureAnnouncement
  @Environment(\.colorScheme) private var scheme
  @Environment(\.displayScale) private var scale
  let reduceMotion: Bool

  var body: some View {
    Group {
      switch page.media {
      case let .image(light, dark):
        still(light: light, dark: dark)
      case let .video(file, light, dark):
        if reduceMotion {
          still(light: light, dark: dark)
        } else if let url = FeatureAnnouncement.resource(file),
                  ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased())
        {
          AnnouncementMovie(url: url)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(page.mediaDescription)
        } else {
          Text(verbatim: page.mediaDescription)
        }
      case .live(.keeperResume):
        ResumeExample()
          .accessibilityElement(children: .contain)
          .accessibilityLabel(page.mediaDescription)
      }
    }
    .padding(16)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.primary.opacity(0.055), in: .rect(cornerRadius: 16))
  }

  @ViewBuilder private func still(light: String, dark: String) -> some View {
    let filename = scheme == .dark ? dark : light
    if let image = FeatureAnnouncement.artwork(filename, scale: scale) {
      Image(image, scale: scale, label: Text(verbatim: page.mediaDescription))
        .resizable().scaledToFit()
    } else {
      Text(verbatim: page.mediaDescription)
    }
  }
}

extension FeatureAnnouncement {
  /// Prefer the rendition nearest the screen's backing scale, including when only @2x/@3x files are supplied.
  static func artwork(_ filename: String, scale: CGFloat) -> CGImage? {
    let path = filename as NSString
    let ext = path.pathExtension
    guard ["png", "heic", "heif"].contains(ext.lowercased()) else { return nil }
    let suffixes = scale >= 3 ? ["@3x", "@2x", ""] : (scale >= 2 ? ["@2x", "@3x", ""] : ["", "@2x", "@3x"])
    for suffix in suffixes {
      let name = path.deletingPathExtension + suffix + "." + ext
      if let url = resource(name), let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
      }
    }
    return nil
  }
}

private struct AnnouncementMovie: View {
  let url: URL
  @State private var player: AVQueuePlayer?
  @State private var loop: AVPlayerLooper?

  var body: some View {
    VideoPlayer(player: player)
      .allowsHitTesting(false)
      .onAppear {
        let queue = AVQueuePlayer()
        queue.isMuted = true
        loop = AVPlayerLooper(player: queue, templateItem: AVPlayerItem(url: url))
        player = queue
        queue.play()
      }
      .onDisappear {
        player?.pause()
        loop?.disableLooping()
        loop = nil
        player = nil
      }
  }
}

/// The same resume view that both session readers use. The example's action changes only this local state.
private struct ResumeExample: View {
  @State private var resumed = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Interactive preview").font(.caption).opacity(0.8)
      if resumed {
        Label("Conversation resumed", systemImage: "terminal").font(.headline)
        Text("trails · Codex").font(.body.monospaced())
        Button("Replay preview") { resumed = false }
      } else {
        KeeperResumeView(
          offer: KeeperResumeOffer(revision: "sample", command: "codex resume trail-notes"),
          folder: "~/Projects/trails", scrollsCommand: false
        ) { resumed = true }
      }
    }
    .buttonStyle(.bordered)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
