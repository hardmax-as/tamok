import Foundation
import MediaPlayer

/// What the Lock Screen, Control Center and AirPods show while Tamok reads a reply aloud.
nonisolated struct NowPlayingInfo: Equatable, Sendable {
  /// The session's title.
  let title: String
  /// "Tamok · Claude".
  let artist: String
  /// "Reply 3 of 5", or nil for an auto-read reply that is not one message.
  let position: String?
  /// The reading speed while playing; 0 while paused.
  let rate: Double
}

/// The remote controls (Lock Screen, Control Center, AirPods) while Read Aloud runs.
struct RemoteCommands {
  var play: () -> Void
  var pause: () -> Void
  var togglePlayPause: () -> Void
  var next: () -> Void
  var previous: () -> Void
}

/// Wraps `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter` so unit tests never touch the system media session.
protocol VoiceNowPlaying: AnyObject {
  func update(_ info: NowPlayingInfo, commands: RemoteCommands)
  func clear()
}

/// For tests and previews: shows nothing.
final class SilentNowPlaying: VoiceNowPlaying {
  func update(_: NowPlayingInfo, commands _: RemoteCommands) {}
  func clear() {}
}

/// The system media session. Remote commands are registered while something plays and removed when it stops, so
/// Tamok never stays the Now Playing app after Read Aloud ends.
final class SystemNowPlaying: VoiceNowPlaying {
  private var commands: RemoteCommands?
  private var registered = false

  func update(_ info: NowPlayingInfo, commands: RemoteCommands) {
    self.commands = commands
    register()
    var values: [String: Any] = [
      MPMediaItemPropertyTitle: info.title,
      MPMediaItemPropertyArtist: info.artist,
      MPNowPlayingInfoPropertyPlaybackRate: info.rate,
      MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
      MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
    ]
    if let position = info.position {
      values[MPMediaItemPropertyAlbumTitle] = position
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = values
    MPNowPlayingInfoCenter.default().playbackState = info.rate > 0 ? .playing : .paused
  }

  func clear() {
    commands = nil
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    MPNowPlayingInfoCenter.default().playbackState = .stopped
    guard registered else { return }
    registered = false
    for command in Self.remoteCommands {
      command.removeTarget(nil)
      command.isEnabled = false
    }
  }

  private static var remoteCommands: [MPRemoteCommand] {
    let center = MPRemoteCommandCenter.shared()
    return [
      center.playCommand, center.pauseCommand, center.togglePlayPauseCommand,
      center.nextTrackCommand, center.previousTrackCommand,
    ]
  }

  private func register() {
    guard !registered else { return }
    registered = true
    let center = MPRemoteCommandCenter.shared()
    let actions: [(MPRemoteCommand, (RemoteCommands) -> Void)] = [
      (center.playCommand, { $0.play() }),
      (center.pauseCommand, { $0.pause() }),
      (center.togglePlayPauseCommand, { $0.togglePlayPause() }),
      (center.nextTrackCommand, { $0.next() }),
      (center.previousTrackCommand, { $0.previous() }),
    ]
    for (command, action) in actions {
      command.isEnabled = true
      command.addTarget { [weak self] _ in
        MainActor.assumeIsolated {
          guard let commands = self?.commands else { return .noActionableNowPlayingItem }
          action(commands)
          return .success
        }
      }
    }
  }
}
