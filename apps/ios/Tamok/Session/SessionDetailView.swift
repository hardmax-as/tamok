import SwiftUI
import TamokClient
import TamokProtocol

/// One session: Chat | Terminal | Changes, the approval card when the agent waits on a prompt, and the composer with
/// the keys sheet and, while the agent works, the stop button.
struct SessionDetailView: View {
  @State private var model: SessionDetailModel
  @State private var resumedSession: String?
  @State private var readOnlyCodex: VerifiedCodexChat?
  @State private var voice: VoiceModel?
  @Environment(\.locale) private var locale
  @State private var pageWidth: CGFloat = 390
  @State private var switcherScroll = SessionSwitcherScroll()
  @State private var headerScroll = SessionHeaderScroll()
  @State private var showsSubagentBrowser = false
  @State private var renaming: RenameTarget?
  @State private var closing: CloseTarget?
  @State private var closedLocally = false
  @Environment(\.dismiss) private var dismiss
  private let onSessionClosed: ((String) -> Void)?
  /// The floating controls' height (TAM-161). The tab view does not pass its bottom bar's inset on to its pages
  /// (iOS 27.2), so each page adds it as safe-area padding: its last row and the jump-to-bottom button stay above.
  @State private var controlsHeight: CGFloat = 0
  /// The floating header's height under the navigation bar: the mode switch, subagents and the approval banner
  /// (TAM-170). Each page adds it as top safe-area padding for the same reason as `controlsHeight`.
  @State private var headerHeight: CGFloat = 0
  /// Live typing (TAM-133): on unless turned off in Settings; never from the background.
  @AppStorage(LiveTypingSetting.storageKey) private var liveTyping = true
  @Environment(\.scenePhase) private var scenePhase
  /// The session's key in the inbox's stored sets (`HostSessionKey`, TAM-55); the plain id goes to the host.
  private let pinKey: String

  init(
    sessionId: String,
    store: HostStore,
    client: (any HostClient)?,
    pinKey: String? = nil,
    onSessionClosed: ((String) -> Void)? = nil
  ) {
    _model = State(initialValue: SessionDetailModel.open(
      sessionId: sessionId, store: store, client: client, key: pinKey.flatMap(HostSessionKey.init)
    ))
    self.pinKey = pinKey ?? sessionId
    self.onSessionClosed = onSessionClosed
  }

  var body: some View {
    Group {
      if let session = model.session {
        if let offer = session.keeperResume {
          KeeperResumeView(offer: offer, folder: session.cwd ?? "") {
            guard let client = model.client, model.session?.keeperResume == offer else { throw CancellationError() }
            let result = try await client.resumeKeeper(session: model.sessionId, revision: offer.revision)
            resumedSession = result.sessionId
          }
          .id(offer.revision)
        } else {
          content(session)
        }
      } else {
        SessionUnavailableView(closedLocally: closedLocally)
      }
    }
    .background { SessionBackground() }
    .alert("Send now?", isPresented: $model.confirmingSendNow) {
      Button("Cancel", role: .cancel) { model.queueConfirmation = nil }
      Button("Send now") { Task { await model.sendQueuedNow() } }
        .accessibilityIdentifier("send-now-confirm")
    } message: {
      Text(model.sendNowMessage)
    }
    .navigationBarTitleDisplayMode(.inline)
    .onGeometryChange(for: CGFloat.self, of: \.size.width) { updateGeometry($0, into: &pageWidth, positive: true) }
    .onChange(of: model.session?.pendingPermission?.id) { model.composerFocused = false }
    .onChange(of: model.session?.terminalInstance) { model.readingPosition.reset() }
    .onChange(of: VerifiedCodexChat(model.session), initial: true) { _, picker in
      if let picker {
        readOnlyCodex = picker
      }
    }
    .onChange(of: verifiedChatID) { _, id in
      if let id {
        resumedSession = id
      }
    }
    .onChange(of: model.mode) { _, new in
      model.readingPosition.switchPane(to: new, following: model.follow.isFollowing)
      switcherScroll.expand()
      headerScroll = SessionHeaderScroll()
      if model.mode == .changes {
        model.composerFocused = false
      }
    }
    .toolbar {
      if let session = model.session {
        ToolbarItem(placement: .principal) {
          SessionHeader(
            session: session, mode: $model.mode, subagentCount: model.subagents.count,
            pinKey: pinKey, hostName: model.store.hostStatus?.hostName, voice: voice,
            onSubagents: { model.composerFocused = false; showsSubagentBrowser = true },
            onRenameTarget: { model.composerFocused = false; renaming = $0 },
            onCloseTarget: { model.composerFocused = false; closing = $0 }
          )
          // Only the native back and pin buttons sit outside the principal item.
          .frame(width: max(0, pageWidth - 128), height: 44)
        }
      }
      ToolbarItem(placement: .topBarTrailing) {
        PinButton(sessionId: pinKey)
      }
      .sharedBackgroundVisibility(.hidden)
    }
    .sheet(isPresented: $showsSubagentBrowser) {
      SubagentsBrowser(sessionId: model.sessionId, store: model.store, client: model.client)
    }
    .sessionManageSheets(renaming: $renaming, closing: $closing, client: model.client) { title in
      closedLocally = true
      if let onSessionClosed {
        onSessionClosed(title)
      } else {
        dismiss()
      }
    }
    .sheet(item: $model.openFile) { reference in
      FilePreviewSheet(reference: reference, previews: model.previews, localPayload: model.localPreview)
    }
    .attachmentPreviews(model)
    .onChange(of: model.currentKeyTarget) { _, current in
      if model.keySheet != current {
        model.keySheet = nil
      }
    }
    .sheet(item: $model.keySheet) { target in
      KeysSheet(model: model, target: target)
        .font(.hanken(.body))
        .tint(Palette.ink)
    }
    .navigationDestination(item: $resumedSession) { id in
      let pin = HostSessionKey(pinKey).map { HostSessionKey(hostId: $0.hostId, sessionId: id).description }
      SessionDetailView(sessionId: id, store: model.store, client: model.client, pinKey: pin)
    }
    .navigationDestination(item: $model.openSubagent) { route in
      SubagentTranscriptView(route: route, store: model.store, client: model.client)
    }
    .navigationDestination(item: Bindable(model.changes).openDiff) { route in
      FileDiffView(route: route, store: model.store, client: model.client, detail: model)
    }
    .task { await model.appear() }
    .sessionVoiceLifecycle(detail: model, sessionKey: pinKey, voice: $voice)
    .onChange(of: liveTyping, initial: true) { model.liveTypingEnabled = liveTyping }
    .onChange(of: scenePhase, initial: true) { model.appIsActive = scenePhase == .active }
    .onChange(of: model.hostEntries, initial: true) { model.reconcile() }
    .onChange(of: model.transcriptSyncedRevision, initial: true) { model.noteTranscriptSynced() }
    .onDisappear {
      voice?.leave()
      voice = nil
      let model = model
      model.keySheet = nil
      model.closeComposer()
      Task { await model.disappear() }
    }
    .alert(
      "Deny \(model.denyCandidate?.tool ?? "")?",
      isPresented: Binding(get: { model.denyCandidate != nil }, set: {
        if !$0 {
          model.cancelDeny()
        }
      })
    ) {
      TextField("Tell the agent what to do instead (optional)", text: $model.denyMessage)
        .accessibilityIdentifier("approval-deny-message")
      Button("Deny", role: .destructive) {
        if let pending = model.prepareDeny() {
          Task { await model.submit(pending) }
        }
      }
      .accessibilityIdentifier("approval-deny-confirm")
      Button("Cancel", role: .cancel) { model.cancelDeny() }
    } message: {
      Text(verbatim: model.denyCandidate?.detail ?? "")
    }
  }

  private var verifiedChatID: String? {
    guard model.session == nil, model.store.liveID != nil else { return nil }
    return readOnlyCodex?.destination(in: model.store.sessions, selected: model.conversationChoice?.thread)
  }

  private func content(_ session: SessionSummary) -> some View {
    VStack(spacing: 0) {
      TabView(selection: $model.mode) {
        Tab(value: SessionDetailModel.Mode.chat) {
          Group {
            if let scope = session.codexConversationScope {
              CodexConversationView(model: model, scope: scope).id(scope)
            } else {
              chatPane(session)
            }
          }
          .modifier(SessionPaneScroll { scrolled(.chat, from: $0, to: $1) })
          .safeAreaPadding(.top, headerHeight)
          .safeAreaPadding(.bottom, controlsInset(session))
          .toolbarVisibility(.hidden, for: .tabBar)
        }
        Tab(value: SessionDetailModel.Mode.terminal) {
          terminalPane(session)
            .contentShape(.rect)
            .simultaneousGesture(TapGesture().onEnded { model.composerFocused = false })
            .safeAreaPadding(.top, headerHeight)
            .safeAreaPadding(.bottom, controlsInset(session))
            .toolbarVisibility(.hidden, for: .tabBar)
        }
        Tab(value: SessionDetailModel.Mode.changes) {
          ChangesView(model: model.changes)
            .modifier(SessionPaneScroll { scrolled(.changes, from: $0, to: $1) })
            .safeAreaPadding(.top, headerHeight)
            .safeAreaPadding(.bottom, controlsInset(session))
            .toolbarVisibility(.hidden, for: .tabBar)
        }
      }
      .tabViewStyle(.tabBarOnly)
      .frame(maxHeight: .infinity)
      // The header floats over the panes as the controls do below (TAM-170): the panes scroll under it, with the
      // app's soft scroll edge (`SoftScrollEdges`) instead of a solid band. The approval buttons and the first row
      // of a tab still have disjoint hit regions: each page starts below the header.
      .safeAreaBar(edge: .top, spacing: 0) {
        VStack(spacing: 0) {
          SessionModeBar(model: model, switcherScroll: switcherScroll, pageWidth: pageWidth)
          SessionResourceLine(entry: model.store.resources.entry(for: session.id))
          paneHeader(session)
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.height) { updateGeometry($0, into: &headerHeight) }
      }
      // The controls float over the transcript (TAM-161): a bar the panes scroll under, with a soft edge.
      // The Changes tab has its own commit box; the header still says when the agent needs you.
      .safeAreaBar(edge: .bottom, spacing: 0) {
        if showsControls(session) {
          controls(session)
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { updateGeometry($0, into: &controlsHeight) }
        }
      }
    }
    .navigationTitle(session.title)
  }
}

extension SessionDetailView {
  private func updateGeometry(_ value: CGFloat, into target: inout CGFloat, positive: Bool = false) {
    guard value.isFinite, positive ? value > 0 : value >= 0, abs(target - value) >= 0.5 else { return }
    target = value
  }

  private func showsControls(_ session: SessionSummary) -> Bool {
    session.codexConversationScope == nil && (model.mode != .changes || model.errorMessage != nil)
  }

  private func controlsInset(_ session: SessionSummary) -> CGFloat {
    showsControls(session) ? controlsHeight : 0
  }

  private func chatPane(_ session: SessionSummary) -> some View {
    ChatView(
      entries: model.transcript,
      hasTranscript: session.capabilities.contains(.readTranscript),
      transcriptState: model.transcriptState,
      retryTranscript: { Task { await model.retryTranscript() } },
      onRefresh: session.capabilities.contains(.readTranscript) ? { await model.refreshTranscriptAndWait() } : nil,
      earlier: model.earlierTranscript,
      loadEarlier: { Task { await model.loadEarlierTranscript() } },
      live: model.showsLiveCard ? (model.liveTail ?? LiveScreenTail(vt: ""), AgentIdentity(session: session)) : nil,
      reply: model.showsLiveCard ? model.liveReply : nil,
      follow: $model.follow,
      shared: model.readingPosition,
      previews: model.previews,
      open: model.openPreview,
      dismissKeyboard: { model.composerFocused = false },
      outbox: model.outbox,
      deliveredIDs: model.deliveredIDs,
      retry: { id in Task { await model.retry(id) } },
      dismiss: { id in model.dismissOutgoing(id) },
      questionCard: session.pendingPermission.flatMap {
        $0.kind == .question && $0.pages == nil ? ApprovalCard($0, model: model) : nil
      },
      sendNow: model.canSendQueuedNow ? { model.requestSendNow() } : nil,
      speakingEntryId: voice?.speakingEntryId,
      onSpeak: voice.map { v in { id, text in v.speakMessage(entryId: id, text: text) } }
    )
  }

  /// Terminal and Changes: the waiting permission as a compact banner (TAM-54).
  @ViewBuilder private func approvalBanner(_ session: SessionSummary) -> some View {
    if model.showsApprovalBanner, let permission = session.pendingPermission {
      if model.mode == .terminal, permission.isScreenDialog,
         permission.pages == nil || (model.canAnswer && model.screen != nil)
      {
        EmptyView()
      } else if permission.requiresMacReview {
        ApprovalEvidenceActions(permission: permission, model: model)
      } else {
        ApprovalBanner(
          permission: permission,
          agent: session.agent,
          answerable: session.capabilities.contains(.answerPermission),
          canAnswer: model.canAnswer,
          allow: { request in Task { await model.allow(request) } },
          deny: { model.requestDeny(permission) },
          open: { model.openApprovalInChat() }
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
      }
    }
  }

  private func scrolled(_ pane: SessionDetailModel.Mode, from previous: CGFloat, to offset: CGFloat) {
    guard model.mode == pane else { return }
    if pane != .chat {
      headerScroll.scrolled(distance: offset)
    }
    switcherScroll.scrolled(from: previous, to: offset)
  }

  private func paneHeader(_ session: SessionSummary) -> some View {
    VStack(spacing: 0) {
      if model.showsConnectionBanner {
        ChatSyncBanner(status: model.connectionBannerStatus) { Task { await model.retryConnection() } }
      }
      if !model.subagents.isEmpty, !model.composerFocused,
         model.mode == .chat ? model.follow.isFollowing : !headerScroll.collapsed
      {
        TimelineView(.periodic(from: .now, by: 30)) { context in
          let list = SubagentList(model.subagents, now: context.date)
          if list.header != .hidden {
            SubagentsSection(list: list, open: { model.open($0) })
              .padding(.horizontal, 16)
              .padding(.bottom, 10)
          }
        }
      }
      approvalBanner(session)
    }
  }

  @ViewBuilder private func terminalPane(_ session: SessionSummary) -> some View {
    if let screen = model.screen {
      TerminalHistoryPane(
        shared: model.readingPosition, snapshot: screen, instance: session.terminalInstance,
        connectionID: model.store.liveID, connection: model.store.connection,
        capabilities: session.capabilities, client: model.client,
        caption: terminalCaption, openChat: { model.mode = .chat },
        userScrolled: { scrolled(.terminal, from: $0, to: $1) },
        hasKeyboard: model.currentKeyTarget != nil, openKeys: { model.openKeys() },
        reconnect: { Task { await model.retryConnection() } }
      )
      .id(session.terminalInstance)
      .id(model.terminalReviewID)
      .id(screen.sessionId)
      #if DEBUG && canImport(SwiftTerm)
        .environment(\.terminalTimingInput, model.terminalTimingInput)
      #endif
    } else {
      EmptyStateView(
        title: session.capabilities.contains(.readScreen) ? "Waiting for the screen…" : "No terminal view",
        symbol: "terminal",
        message: session.capabilities.contains(.readScreen)
          ? "The host has not sent this session's screen yet."
          : "This session's source can't share its screen."
      )
      .frame(maxHeight: .infinity)
      .accessibilityIdentifier("terminal-empty")
    }
  }

  private func terminalCaption(_ screen: ScreenSnapshot) -> String {
    let size = screen.columns.flatMap { cols in screen.rows.map { "\(cols)×\($0)" } } ?? "Host size unknown"
    return "\(size) · \(SessionFormatting.clock(screen.capturedAt)) · read-only · pinch to zoom"
  }

  private func controls(_ session: SessionSummary) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      if let error = model.errorMessage {
        SessionDetailErrorBanner(error: error, dismiss: model.dismissError)
      }
      SessionDialogControls(session: session, model: model)
      if model.mode == .terminal, model.canSendQueuedNow {
        QueuedSendNowBar(count: model.queuedCount) { model.requestSendNow() }
      }
      if session.pendingPermission != nil, model.mode != .changes {
        PendingComposerView(session: session, model: model)
      } else if model.mode != .changes {
        // The Changes tab has its own commit box.
        ComposerView(model: model, voice: voice)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
  }
}
