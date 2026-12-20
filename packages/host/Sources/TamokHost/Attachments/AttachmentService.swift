import Foundation
import TamokProtocol

/// Attachments and file previews on the host (TAM-25): the store for uploads, the access policy for previews,
/// and the session roots they need. The worktree comes from the session's own cwd (as the Changes tab finds it),
/// never from anything the client sends.
public struct AttachmentService: Sendable {
  public let store: AttachmentStore
  let policy: FileAccessPolicy
  let changes: ChangesService

  public init(store: AttachmentStore, changes: ChangesService, home: String = NSHomeDirectory()) {
    self.store = store
    self.changes = changes
    policy = FileAccessPolicy(home: home)
  }

  init(store: AttachmentStore, changes: ChangesService, policy: FileAccessPolicy) {
    self.store = store
    self.changes = changes
    self.policy = policy
  }

  /// The session's worktree root (fixture override, then git), else its cwd.
  func worktree(for session: SessionSummary) async -> String? {
    if let root = await changes.worktreeRoot(for: session) {
      return root
    }
    guard session.source != "orca", let cwd = session.cwd, cwd.hasPrefix("/") else { return nil }
    return cwd
  }

  /// Ordinary worktree reads do not need a transcript scan. Only a named temporary file uses a transcript lookup.
  func read(
    _ request: FileReadRequest,
    session: SessionSummary,
    transcript: () async -> [TranscriptEntry]
  ) async throws -> FilePreviewReader.Chunk {
    guard !session.isStoredPiHistory else { throw SourceError.notSupported }
    let root = await worktree(for: session)
    let folder = store.folder(for: session.id).path
    do {
      let location: FileAccessPolicy.Location
      let initial = locateWithoutTranscript(request.path, worktree: root, attachments: folder)
      switch initial {
      case let .success(found):
        location = found
      case .failure(.outsideRoots):
        guard session.agent.lowercased() != "pi",
              session.source != "orca" else { throw FileAccessPolicy.Denial.outsideRoots }
        let entries = await transcript()
        let mentions = Set(entries.flatMap(FileReferences.references).map(\.path))
        location = try policy.locate(request.path, worktree: root, attachments: folder, mentioned: mentions.contains)
      case let .failure(denial):
        throw denial
      }
      return try FilePreviewReader.read(
        realPath: location.path,
        offset: request.offset,
        thumbnailPixels: request.thumbnailPixels,
        requiresOwnedFile: location.requiresOwnedFile
      )
    } catch let error as FileAccessPolicy.Denial {
      throw WireError(preview: error.refusal)
    } catch let error as WireError {
      throw error
    } catch {
      throw WireError(preview: .unreadable)
    }
  }

  private func locateWithoutTranscript(
    _ path: String,
    worktree: String?,
    attachments: String
  ) -> Result<FileAccessPolicy.Location, FileAccessPolicy.Denial> {
    do {
      return try .success(policy.locate(path, worktree: worktree, attachments: attachments) { _ in false })
    } catch {
      return .failure(error)
    }
  }
}

extension AttachmentService {
  /// Send sizes with changed transcript rows so a phone showing compact chips need not request any file.
  func addFileSizes(
    to entries: [TranscriptEntry],
    session: SessionSummary,
    images: TranscriptImages
  ) async
    -> [TranscriptEntry]
  {
    guard session.agent.lowercased() != "pi" else { return entries }
    let refs = entries.map(FileReferences.references)
    let root = refs.contains { !$0.isEmpty } ? await worktree(for: session) : nil
    let folder = store.folder(for: session.id).path
    return zip(entries, refs).map { entry, references in
      var copy = entry
      var sizes: [String: Int] = [:]
      var refusals: [String: FilePreviewRefusal] = [:]
      for ref in references {
        do throws(FileAccessPolicy.Denial) {
          let location = try policy
            .locate(ref.path, worktree: root, attachments: folder) { session.source != "orca" && $0 == ref.path }
          sizes[ref.path] = location.size
        } catch {
          // A file being written can appear after its tool call. Only permanent policy refusals disable a chip.
          switch error {
          case .outsideRoots, .sensitive, .invalidPath: refusals[ref.path] = error.refusal
          case .unreadable, .notFound, .notAFile: break
          }
        }
      }
      copy.fileRefusals = refusals.isEmpty ? nil : refusals
      for id in entry.toolResult?.imageIDs ?? [] {
        sizes[id] = images.byteCount(id, sessionID: session.id)
      }
      copy.fileSizes = sizes.isEmpty ? nil : sizes
      return copy
    }
  }
}
