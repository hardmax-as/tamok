import Foundation
import TamokProtocol

/// The per-session streams behind `subscribe`: transcript polling with append/replace, and screen
/// polling with change detection. Plus the size caps that keep every frame under `WireLimits`
/// (transcript frames in TranscriptFrames.swift).
enum SubscriptionStreams {
  struct ScreenKey: Equatable {
    let vt: String
    let columns: Int?
    let rows: Int?

    init(_ snapshot: ScreenSnapshot) {
      vt = snapshot.vt
      columns = snapshot.columns
      rows = snapshot.rows
    }
  }

  /// Sends the transcript (replace on the first send), then appended entries as they arrive, and says when it
  /// cannot (TranscriptStream.swift, TAM-179).
  static func transcript(
    _ sessionId: String,
    registry: SessionRegistry,
    outbox: Outbox,
    interval: Duration,
    attachments: AttachmentService? = nil
  ) async {
    var stream = TranscriptStream(
      sessionId: sessionId, registry: registry, outbox: outbox, attachments: attachments, interval: interval
    )
    await stream.run()
  }

  /// Sends the screen when it changes: as it changes, at most once per `pace`, where the source can follow it
  /// (TAM-163), and otherwise at most once per `interval`.
  static func screen(
    _ sessionId: String,
    registry: SessionRegistry,
    outbox: Outbox,
    interval: Duration,
    pace: Duration = .milliseconds(50)
  ) async {
    var last: ScreenKey?
    if await follow(sessionId, registry: registry, outbox: outbox, pace: pace, last: &last) {
      return
    }
    while !Task.isCancelled {
      do {
        if let snapshot = try await registry.screen(sessionID: sessionId),
           last != ScreenKey(snapshot)
        {
          last = ScreenKey(snapshot)
          outbox.yield(.screen(fitted(snapshot)))
        }
      } catch SourceError.unknownSession {
        return
      } catch SourceError.notSupported {
        return
      } catch {
        // Adapter hiccup: try again next tick.
      }
      try? await Task.sleep(for: interval)
    }
  }

  /// Follows the screen where the source can. False when the caller should poll instead.
  private static func follow(
    _ sessionId: String, registry: SessionRegistry, outbox: Outbox, pace: Duration, last: inout ScreenKey?
  ) async -> Bool {
    guard let follower = try? await registry.followScreen(sessionID: sessionId) else { return false }
    defer { follower.close() }
    do {
      var next: ScreenSnapshot? = try await follower.first()
      while !Task.isCancelled {
        if let snapshot = next {
          let snapshot = try await registry.followed(snapshot, sessionID: sessionId)
          if last != ScreenKey(snapshot) {
            last = ScreenKey(snapshot)
            outbox.yield(.screen(fitted(snapshot)))
          }
          // Changes meanwhile wait as one notice: the next snapshot is the latest screen.
          try await Task.sleep(for: pace)
        }
        next = try await follower.next(until: .now + .seconds(5))
      }
      return true
    } catch SourceError.unknownSession {
      return true
    } catch {
      return Task.isCancelled // The keeper went away or refused: poll as before.
    }
  }

  /// Sends the hook-fed streaming reply (TAM-44) when it changes, and an empty text once it is gone, at most
  /// once per `interval`. Nothing is sent while a session has never had any.
  static func streamingText(
    _ sessionId: String,
    registry: SessionRegistry,
    outbox: Outbox,
    interval: Duration
  ) async {
    var last: StreamingText?
    while !Task.isCancelled {
      let current = await registry.streamingText(sessionID: sessionId)
      if let current, current != last {
        outbox.yield(.streamingText(current))
      } else if current == nil, let previous = last {
        outbox.yield(.streamingText(StreamingText(
          sessionId: sessionId, text: "", source: previous.source, complete: true, truncated: false, updatedAt: Date()
        )))
      }
      last = current
      try? await Task.sleep(for: interval)
    }
  }

  /// What to send after a transcript poll: appended entries, a full replace, or nothing.
  static func transcriptUpdate(previous: [TranscriptEntry]?, current: [TranscriptEntry])
    -> (entries: [TranscriptEntry], replace: Bool)?
  {
    guard let previous else { return (current, true) }
    if current.count >= previous.count, Array(current.prefix(previous.count)) == previous {
      return current.count > previous.count ? (Array(current.dropFirst(previous.count)), false) : nil
    }
    return (current, true)
  }

  // MARK: Size caps

  static func capped(_ entry: TranscriptEntry) -> TranscriptEntry {
    var entry = entry
    entry.text = WireLimits.truncate(entry.text, to: WireLimits.maxTextCharacters)
    return entry
  }

  /// Caps the VT text at `maxScreenBytes`, then drops the oldest part until the encoded frame fits.
  static func fitted(_ snapshot: ScreenSnapshot) -> ScreenSnapshot {
    var snapshot = snapshot
    snapshot.vt = suffix(snapshot.vt, maxBytes: WireLimits.maxScreenBytes)
    while let size = ClientConnection.encode(.screen(snapshot))?.utf8.count, size > WireLimits.maxFrameBytes,
          !snapshot.vt.isEmpty
    {
      snapshot.vt = String(snapshot.vt.dropFirst(max(1, snapshot.vt.count / 4)))
    }
    return snapshot
  }

  static func suffix(_ text: String, maxBytes: Int) -> String {
    guard text.utf8.count > maxBytes else { return text }
    var result = Substring(text)
    while result.utf8.count > maxBytes {
      result = result.dropFirst(max(1, (result.utf8.count - maxBytes) / 4))
    }
    return String(result)
  }
}
