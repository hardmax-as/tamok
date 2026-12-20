import SwiftUI
import TamokClient
import TamokProtocol
import UIKit

/// A repo's logo when its host could serve one (TAM-22), else a monogram. The image is asked for once per hash
/// and decoded once into a small thumbnail; it never comes from the network.
struct RepoLogoView: View {
  private struct LogoTaskID: Equatable {
    let hash: String?
    let liveID: UUID?
  }

  let repo: RepoEntry
  /// The machine whose catalog lists the repo (TAM-55); nil for a repo only sessions name: a monogram.
  let store: HostStore?
  var size: CGFloat = 28
  @Environment(\.hostClient) private var client

  var body: some View {
    Group {
      if let logo = store?.logo(for: repo.id), let image = RepoLogoImages.thumbnail(logo) {
        Image(uiImage: image)
          .resizable()
          .interpolation(.high)
          .scaledToFill()
          .accessibilityIdentifier("repo-logo-\(repo.name)")
      } else {
        RepoMonogramView(repo: repo, size: size)
      }
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    .accessibilityHidden(true)
    .task(id: LogoTaskID(hash: repo.logo?.hash, liveID: store?.liveID)) {
      guard let store, let client, store.connection.isLive, let hash = repo.logo?.hash,
            store.beginLogoRequest(repo.id)
      else { return }
      do {
        try await client.readRepoLogo(repoId: repo.id)
        if Task.isCancelled, store.needsLogo(repo.id) {
          store.cancelLogoRequest(repo.id, hash: hash)
        }
      } catch {
        store.cancelLogoRequest(repo.id, hash: hash)
      }
    }
  }
}

/// One or two letters on a soft tile ("marketing-site" → "MS"), or a folder symbol for a plain folder.
struct RepoMonogramView: View {
  let repo: RepoEntry
  var size: CGFloat = 28

  var body: some View {
    ZStack {
      Palette.inkSecondary.opacity(0.16)
      if repo.kind == .git {
        Text(verbatim: RepoMonogram.letters(repo.name))
          .font(.hanken(size: size * 0.42, relativeTo: .caption, weight: .bold))
          .foregroundStyle(Palette.ink)
      } else {
        Image(systemName: "folder.fill")
          .font(.system(size: size * 0.42, weight: .semibold))
          .foregroundStyle(Palette.inkSecondary)
      }
    }
    .accessibilityIdentifier("repo-monogram-\(repo.name)")
  }
}

enum RepoMonogram {
  /// The first letter of the first two words, split on `-`, `_`, `.` and spaces; one letter for one word.
  static func letters(_ name: String) -> String {
    let words = name.split { "-_. ".contains($0) }.filter { $0.first?.isLetter == true || $0.first?.isNumber == true }
    let letters = words.prefix(2).compactMap(\.first).map { String($0).uppercased() }
    return letters.isEmpty ? "?" : letters.joined()
  }
}

/// Decoded logo thumbnails by hash. Untrusted bytes go through ImageIO once and are cut to a 64 pt square.
enum RepoLogoImages {
  private static var cache: [String: UIImage] = [:]

  static func thumbnail(_ logo: RepoLogo) -> UIImage? {
    if let cached = cache[logo.hash] {
      return cached
    }
    guard logo.data.count <= WireLimits.maxRepoLogoBytes,
          let image = UIImage(data: logo.data)?.preparingThumbnail(of: CGSize(width: 64, height: 64))
    else { return nil }
    if cache.count > 64 {
      cache.removeAll()
    }
    cache[logo.hash] = image
    return image
  }
}
