import SwiftUI
import TamokClient
import TamokProtocol

struct NotificationReview: Identifiable {
  let id = UUID()
  let signed: AuthenticatedPushAction
  let hostID: String
  let permission: PermissionRequest
  let detail: SessionDetailModel
}

extension PushCoordinator {
  func perform(
    _ action: PushNotificationAction,
    notification: AuthenticatedPushAction,
    text: String?,
    model: AppModel
  ) async {
    let owners = model.hosts.filter { $0.record?.pushKeyId == notification.keyID }
    guard owners.count == 1, let host = owners.first else { return }
    if !host.store.connection.isLive {
      // The app may have been suspended since the running attempt started, so its socket is not to be trusted.
      await host.connection.reconnectNow()
    }
    let deadline = ContinuousClock.now + .seconds(5)
    while !host.store.connection.isLive || notification.resolve(in: [host.routingHost]) == nil,
          !Task.isCancelled, ContinuousClock.now < deadline
    {
      try? await Task.sleep(for: .milliseconds(100))
    }
    guard !Task.isCancelled, let key = notification.resolve(in: model.hosts.map(\.routingHost)),
          model.host(id: key.hostId) === host, let liveID = host.store.liveID,
          host.store.connection.isLive, let row = host.store.sessions[key.sessionId],
          let effect = action.effect(binding: notification.binding, row: row, text: text)
    else {
      actionError = "The request changed or its host is unavailable. Open the session to check."
      return
    }
    do throws(ConnectionError) {
      switch effect {
      case let .review(permission):
        actionReview = NotificationReview(
          signed: notification,
          hostID: host.id,
          permission: permission,
          detail: SessionDetailModel(
            sessionId: row.id,
            store: host.store,
            client: host.client
          )
        )
      case let .answer(id, decision):
        try await host.client.answer(permissionId: id, decision: decision, sessionId: row.id)
      case let .message(revision, text):
        try await host.client.broadcast(text, sessionId: row.id, revision: revision, liveID: liveID)
      }
    } catch { actionError = error.message }
  }
}

struct NotificationReviewView: View {
  let route: NotificationReview
  @Environment(AppModel.self) private var app
  @Environment(\.dismiss) private var dismiss
  @Environment(PushCoordinator.self) private var push
  private var model: SessionDetailModel {
    route.detail
  }

  var body: some View {
    if let host = app.host(id: route.hostID), host.store === model.store, host.record?.pushKeyId == route.signed.keyID,
       model.isLive, let session = model.session, PushActionBinding(session) == route.signed.binding
    {
      if route.permission.pages != nil {
        PagedApprovalReview(permission: route.permission, model: model, allowsAnswer: canSubmit)
      } else if route.permission.requiresMacReview {
        NavigationStack {
          if model.capabilities.contains(.readScreen) {
            Group {
              if let screen = model.screen {
                TerminalScreenView(snapshot: screen)
              } else {
                ProgressView("Waiting for the live terminal")
              }
            }
            .task { await model.appear() }
            .onDisappear {
              let key = HostSessionKey(hostId: route.hostID, sessionId: model.sessionId)
              if push.onScreenSessionId != key.text {
                Task { await model.disappear() }
              }
            }
          } else {
            Text("Review this request on the Mac.")
          }
        }
      } else if route.permission.kind == .toolUse {
        ApprovalReview(permission: route.permission, canAnswer: model.canAnswer && canSubmit) {
          Task { await model.allow(route.permission); finish() }
        }
      } else {
        NavigationStack {
          ScrollView {
            VStack(alignment: .leading, spacing: 16) {
              Text(verbatim: route.permission.summary).font(.headline)
              Text(verbatim: route.permission.detail).textSelection(.enabled)
              ForEach(route.permission.choices, id: \.self) { choice in
                if canSubmit {
                  Button(choice) { Task { await model.choose(choice, for: route.permission); finish() } }
                    .disabled(!model.canAnswer || !route.permission.permits(.answer(choice)))
                } else {
                  Text(verbatim: choice)
                }
              }
            }.padding()
          }.navigationTitle("Review request")
        }
      }
    } else {
      ContentUnavailableView(
        "Request no longer pending",
        systemImage: "clock",
        description: Text("Close this review and check the session.")
      )
    }
  }

  private var canSubmit: Bool {
    if case .permission(_, _, .reviewOnly) = route.signed.binding.subject {
      return false
    }
    return true
  }

  private func finish() {
    if let error = model.errorMessage {
      push.actionError = error
    }
    dismiss()
  }
}
