import Foundation
import TamokClient
import TamokProtocol

// MARK: - Live card (TAM-16, TAM-44)

extension SessionDetailModel {
  struct LiveTailCache {
    let capturedAt: Date
    let size: Int
    let tail: LiveScreenTail
    /// The screen fallback for the streaming reply (TAM-44), parsed from the same snapshot.
    let reply: ScreenReplyText?
  }

  /// The last screen lines above the agent's prompt, from the host's latest screen snapshot.
  var liveTail: LiveScreenTail? {
    parsedScreen?.tail
  }

  /// The reply while it streams (TAM-44): the host's hook text, else the last text block on the screen; nil
  /// once the transcript holds the final message.
  var liveReply: LiveReply? {
    LiveReply.pick(streaming: store.streamingTexts[sessionId], screen: parsedScreen?.reply, transcript: transcript)
  }

  private var parsedScreen: LiveTailCache? {
    guard let screen else {
      return nil
    }
    if let cache = liveTailCache, cache.capturedAt == screen.capturedAt, cache.size == screen.vt.utf8.count {
      return cache
    }
    let cache = LiveTailCache(
      capturedAt: screen.capturedAt,
      size: screen.vt.utf8.count,
      tail: LiveScreenTail(vt: screen.vt),
      reply: ScreenReplyText(vt: screen.vt, agent: session?.agent ?? "")
    )
    liveTailCache = cache
    return cache
  }
}
