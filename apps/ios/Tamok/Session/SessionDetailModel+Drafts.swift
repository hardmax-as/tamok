import Foundation
import TamokClient
import TamokProtocol

extension SessionDetailModel {
  /// Text or attachments that Send would deliver. The composer shows Send only then (TAM-161).
  var hasDraftToSend: Bool {
    !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
  }

  var canSend: Bool {
    canCompose && isLive && !isSending && hasDraftToSend && draft.count <= WireLimits.maxComposerCharacters
  }

  /// The exact text the host will paste into the terminal (followed by Enter): the draft as typed,
  /// with no trimming or rewriting.
  var outgoingText: String? {
    draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draft
  }

  func restoreComposerDraft() {
    deferDraftSave = true
    defer { deferDraftSave = false }
    do {
      if let saved = try draftStore?.load() {
        draft = saved.text
        attachments = saved.attachments
        liveDraft = saved.live
        outbox = saved.sending
        persistedSends = outbox
        deliveredOrder = saved.deliveredOrder
        deliveredIDs = Set(deliveredOrder)
        restoredDraftID = saved.restoredDraftID
      }
    } catch {
      draftLoadFailed = true
      errorMessage = "The saved draft could not be opened. Try again when the phone is unlocked."
    }
  }

  func scheduleComposerDraftSave() {
    guard !deferDraftSave else { return }
    pendingDraftSave?.cancel()
    let delay = draftSaveDebounce
    guard delay > .zero else {
      pendingDraftSave = nil
      saveComposerDraft()
      return
    }
    pendingDraftSave = Task { [weak self] in
      do {
        try await Task.sleep(for: delay)
      } catch {
        return
      }
      guard !Task.isCancelled else { return }
      self?.pendingDraftSave = nil
      self?.saveComposerDraft()
    }
  }

  /// Synchronously persists any pending debounced keystroke draft save.
  @discardableResult
  func flushComposerDraft() -> Bool {
    guard pendingDraftSave != nil else { return true }
    pendingDraftSave?.cancel()
    pendingDraftSave = nil
    return saveComposerDraft()
  }

  @discardableResult
  func saveComposerDraft() -> Bool {
    guard !deferDraftSave else { return true }
    pendingDraftSave?.cancel()
    pendingDraftSave = nil
    guard !draftLoadFailed else {
      errorMessage = "The saved draft could not be opened. Try again when the phone is unlocked."
      return false
    }
    if draft.isEmpty, attachments.isEmpty, let id = restoredDraftID, !isSending {
      // The user cleared the restored draft. Its failed row no longer needs a durable retry copy.
      persistedSends.removeAll { $0.id == id }
      outbox.removeAll { $0.id == id }
      restoredDraftID = nil
    }
    do {
      try draftStore?.save(.init(
        text: draft, attachments: attachments, live: liveDraft,
        sending: persistedSends, deliveredOrder: deliveredOrder, restoredDraftID: restoredDraftID
      ))
      return true
    } catch {
      errorMessage = "The draft could not be saved on this phone."
      return false
    }
  }

  final class OpenDetail {
    weak var model: SessionDetailModel?
    init(_ model: SessionDetailModel) {
      self.model = model
    }
  }

  static func open(
    sessionId: String, store: HostStore, client: (any HostClient)?, key: HostSessionKey?
  ) -> SessionDetailModel {
    guard let key else { return SessionDetailModel(sessionId: sessionId, store: store, client: client) }
    openDetails = openDetails.filter { $0.value.model != nil }
    if let existing = openDetails[key]?.model, existing.store === store {
      return existing
    }
    let model = SessionDetailModel(
      sessionId: sessionId, store: store, client: client, draftStore: ComposerDraftStore.device(key: key)
    )
    openDetails[key] = OpenDetail(model)
    return model
  }

  /// Locates an open detail model for the given session and host store so pushed diff screens
  /// can stage review comments into its composer draft without changing navigation props (TAM-247).
  static func activeDetail(sessionId: String, store: HostStore) -> SessionDetailModel? {
    openDetails = openDetails.filter { $0.value.model != nil }
    for entry in openDetails.values {
      if let model = entry.model, model.sessionId == sessionId, model.store === store {
        return model
      }
    }
    return nil
  }

  /// Appends a diff review comment into the composer draft and saves it locally (TAM-247).
  /// Never sends or types into the remote session; the user reviews and taps Send explicitly.
  @discardableResult
  func stageDiffComment(_ comment: DiffReviewComment) -> Bool {
    guard canCompose, !comment.isEmpty else { return false }
    draft = DiffReviewComment.append(comment, to: draft)
    return true
  }

  static func forgetDrafts(hostId: String) {
    for (key, detail) in openDetails where key.hostId == hostId {
      detail.model?.pendingDraftSave?.cancel()
      detail.model?.pendingDraftSave = nil
      detail.model?.draftLoadFailed = true
    }
    openDetails = openDetails.filter { $0.key.hostId != hostId }
    ComposerDraftStore.forget(hostId: hostId)
  }
}
