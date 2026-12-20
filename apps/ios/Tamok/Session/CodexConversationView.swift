import SwiftUI
import TamokClient
import TamokProtocol

struct CodexConversationView: View {
  let model: SessionDetailModel
  let scope: UUID
  @State private var page: CodexConversationPage?
  @State private var receivedOn: UUID?
  @State private var error: String?
  @State private var threadID = ""
  @State private var retry = 0

  private var read: CodexConversationRead {
    if let choice = model.conversationChoice, choice.scope == scope, choice.sessionId == model.sessionId {
      return choice
    }
    return CodexConversationRead(sessionId: model.sessionId, scope: scope)
  }

  private struct Refresh: Equatable {
    let read: CodexConversationRead
    let connection: UUID?
    let retry: Int
  }

  var body: some View {
    let refresh = Refresh(read: read, connection: model.store.liveID, retry: retry)
    VStack(spacing: 8) {
      HStack {
        Label("Read-only conversation", systemImage: "eye")
        Spacer()
        if read.thread != nil {
          Button("Change") { model.conversationChoice = nil }
        }
      }
      .font(.subheadline)
      .padding(.horizontal)
      if model.store.liveID == nil {
        Text("Waiting for the host…")
      } else if let error {
        ContentUnavailableView {
          Label("Conversation unavailable", systemImage: "text.bubble")
        } description: {
          Text(verbatim: error)
        } actions: {
          Button("Retry") { retry += 1 }
        }
      } else if let page, page.read == read, receivedOn == refresh.connection {
        if read.thread == nil {
          choices(page.choices)
        } else {
          if let choice = page.choices.first {
            choiceLabel(choice)
          }
          if page.entries.isEmpty {
            Text("No messages in this conversation yet.")
          } else {
            ChatView(
              entries: page.entries,
              hasTranscript: true,
              live: nil,
              reply: nil,
              follow: Bindable(model).follow,
              shared: model.readingPosition
            )
          }
        }
      } else {
        ProgressView("Reading conversations…")
      }
      Spacer(minLength: 0)
    }
    .onChange(of: read) {
      model.readingPosition.reset()
      model.follow.resume()
    }
    .task(id: refresh) {
      error = nil
      page = nil
      guard let client = model.client, let connection = refresh.connection else { return }
      do {
        repeat {
          let reply = try await client.readCodexConversation(refresh.read)
          guard !Task.isCancelled, read == refresh.read, model.store.liveID == connection else { return }
          page = reply
          receivedOn = connection
          guard refresh.read.thread != nil else { return }
          try await Task.sleep(for: .seconds(5))
        } while !Task.isCancelled
      } catch {
        guard !Task.isCancelled, read == refresh.read, model.store.liveID == connection else { return }
        page = nil
        self.error = "The host could not verify this conversation. Refresh the list to choose again."
      }
    }
  }

  private func choose(_ thread: UUID) {
    threadID = ""
    model.conversationChoice = CodexConversationRead(sessionId: model.sessionId, scope: scope, thread: thread)
  }

  private func choiceLabel(_ choice: CodexConversationPage.Choice) -> some View {
    VStack(alignment: .leading) {
      Text(verbatim: choice.title.isEmpty ? "Codex conversation" : choice.title)
      Text(verbatim: choice.updatedAt.formatted() + " · " + choice.id.uuidString.suffix(8))
        .font(.caption).foregroundStyle(.secondary)
    }
  }

  private func choices(_ choices: [CodexConversationPage.Choice]) -> some View {
    List {
      Section("Choose a recent conversation") {
        if choices.isEmpty {
          Text("No recent conversations in this folder.")
        }
        ForEach(choices) { choice in
          Button { choose(choice.id) } label: {
            choiceLabel(choice)
          }
        }
      }
      Section("Open by thread ID") {
        TextField("Codex thread UUID", text: $threadID)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
        Button("Read conversation") {
          if let thread = UUID(uuidString: threadID) {
            choose(thread)
          }
        }
        .disabled(UUID(uuidString: threadID) == nil)
      }
    }
    .listStyle(.plain)
  }
}
