import AppIntents
import Foundation
import SwiftUI

struct InboxSessionEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Session"
  static let defaultQuery = InboxSessionQuery()
  let id: String
  let title: String
  let machine: String

  init(_ row: InboxSurfaceSession) {
    id = row.id
    title = row.title
    machine = row.machine
  }

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(title)", subtitle: "\(machine)")
  }
}

struct InboxSessionQuery: EntityStringQuery {
  var snapshot: @Sendable () -> InboxSnapshot = { InboxSnapshot.read() }

  func entities(for identifiers: [String]) async throws -> [InboxSessionEntity] {
    let available = Dictionary(uniqueKeysWithValues: snapshot().sessions.map { ($0.id, $0) })
    return identifiers.compactMap { available[$0].map(InboxSessionEntity.init) }
  }

  func entities(matching string: String) async throws -> [InboxSessionEntity] {
    snapshot().sessions.filter { $0.title.localizedCaseInsensitiveContains(string) }
      .map(InboxSessionEntity.init)
  }

  func suggestedEntities() async throws -> [InboxSessionEntity] {
    snapshot().sessions.prefix(12).map(InboxSessionEntity.init)
  }
}

struct WhatNeedsMeIntent: AppIntent {
  static let title: LocalizedStringResource = "What needs me?"
  static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

  func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
    let answer = InboxSnapshot.read().answer
    return .result(dialog: "\(answer)", view: InboxAnswerView(answer: answer))
  }
}

struct OpenInboxSessionIntent: OpenIntent, TargetContentProvidingIntent {
  static let title: LocalizedStringResource = "Open session"
  @Parameter(title: "Session") var target: InboxSessionEntity
}

enum InboxLocation: String, AppEnum {
  case inbox
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Destination"
  static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.inbox: "Inbox"]
}

struct OpenInboxIntent: OpenIntent, TargetContentProvidingIntent {
  static let title: LocalizedStringResource = "Open inbox"
  @Parameter(title: "Destination") var target: InboxLocation

  init() {
    target = .inbox
  }
}
