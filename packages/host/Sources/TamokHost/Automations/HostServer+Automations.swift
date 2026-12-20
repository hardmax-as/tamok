import Foundation
import Hummingbird
import TamokProtocol

/// Local HookSocket payload for `tamok-host automations ...` (`POST /cli/automations`).
enum AutomationCLIRequest: Codable, Equatable, Sendable {
  case list
  case status
  case upsert(AutomationRule)
  case delete(id: String)
  case toggle(id: String, enabled: Bool)
  case runNow(id: String)
}

enum AutomationCLIResponse: Codable, Equatable, Sendable {
  case snapshot(AutomationsSnapshot)
  case upserted(AutomationRuleUpsertResponse)
  case deleted(AutomationDeleteResponse)
  case ran(AutomationRunResponse)
}

/// Authenticated `/v1/automations` HTTP routes and local `/cli/automations` HookSocket routes (`TAM-249`).
extension HostServer {
  private static let maxAutomationBodyBytes = 64 * 1024

  func addAutomationRoutes(to router: Router<TamokRequestContext>) {
    router.get("/v1/automations") { request, context -> Response in
      try checkClientPeer(request, context)
      _ = try await authenticateDevice(request)
      return try await Self.encodeAutomationResponse { try await automations.snapshot() }
    }

    router.post("/v1/automations") { request, context -> Response in
      try checkClientPeer(request, context)
      guard request.headers[HeaderNames.origin] == nil else { throw HTTPError(.forbidden) }
      let device = try await authenticateDevice(request)
      let rule = try await Self.decodeAutomationBody(AutomationRule.self, from: request)
      return try await Self.encodeAutomationResponse {
        try await auditedAutomationRule(deviceId: device.id, detail: Self.upsertAuditDetail(rule)) {
          try await automations.upsertRule(rule)
        }
      }
    }

    router.delete("/v1/automations/:id") { request, context -> Response in
      try checkClientPeer(request, context)
      guard request.headers[HeaderNames.origin] == nil else { throw HTTPError(.forbidden) }
      let device = try await authenticateDevice(request)
      let id = try Self.automationIDParameter(from: context)
      return try await Self.encodeAutomationResponse {
        try await auditedAutomationRule(deviceId: device.id, detail: "delete rule=\(id)") {
          try await automations.deleteRule(id: id)
        }
      }
    }

    router.post("/v1/automations/:id/run") { request, context -> Response in
      try checkClientPeer(request, context)
      guard request.headers[HeaderNames.origin] == nil else { throw HTTPError(.forbidden) }
      let device = try await authenticateDevice(request)
      let id = try Self.automationIDParameter(from: context)
      return try await Self.encodeAutomationResponse {
        try await automations.runNow(ruleId: id, requestedBy: device.id)
      }
    }

    router.post("/v1/automations/:id/toggle") { request, context -> Response in
      try checkClientPeer(request, context)
      guard request.headers[HeaderNames.origin] == nil else { throw HTTPError(.forbidden) }
      let device = try await authenticateDevice(request)
      let id = try Self.automationIDParameter(from: context)
      let body = try await Self.decodeAutomationBody(AutomationToggleRequest.self, from: request)
      return try await Self.encodeAutomationResponse {
        try await auditedAutomationRule(deviceId: device.id, detail: "toggle rule=\(id) enabled=\(body.enabled)") {
          try await automations.toggleRule(id: id, enabled: body.enabled)
        }
      }
    }
  }

  func addAutomationHookRoutes(to router: Router<TamokRequestContext>) {
    router.post("/cli/automations") { request, context -> Response in
      try await checkLocalHook(request, context)
      let command = try await Self.decodeAutomationBody(AutomationCLIRequest.self, from: request)
      do {
        let reply = try await handleAutomationCLI(command)
        return try Self.json(WireCoding.wireEncoder().encode(reply))
      } catch let error as AutomationStoreError {
        return try Self.automationErrorResponse(status: .unprocessableContent, message: error.message)
      } catch let error as AutomationValidationError {
        return try Self.automationErrorResponse(status: .unprocessableContent, message: error.message)
      } catch let error as WireError {
        return try Self.automationErrorResponse(status: .internalServerError, message: error.message)
      }
    }
  }

  private func handleAutomationCLI(_ request: AutomationCLIRequest) async throws -> AutomationCLIResponse {
    switch request {
    case .list, .status:
      try await .snapshot(automations.snapshot())
    case let .upsert(rule):
      try await auditedAutomationRule(deviceId: "local-cli", detail: Self.upsertAuditDetail(rule)) {
        try await .upserted(automations.upsertRule(rule))
      }
    case let .delete(id):
      try await auditedAutomationRule(deviceId: "local-cli", detail: "delete rule=\(id)") {
        try await .deleted(automations.deleteRule(id: id))
      }
    case let .toggle(id, enabled):
      try await auditedAutomationRule(deviceId: "local-cli", detail: "toggle rule=\(id) enabled=\(enabled)") {
        try await .upserted(automations.toggleRule(id: id, enabled: enabled))
      }
    case let .runNow(id):
      try await .ran(automations.runNow(ruleId: id, requestedBy: "local-cli"))
    }
  }

  private func auditedAutomationRule<T>(
    deviceId: String,
    detail: String,
    work: () async throws -> T
  ) async throws -> T {
    let intent = AuditEntry(
      time: Date(), deviceId: deviceId, sessionId: "", kind: .automationRule,
      byteCount: 0, result: AuditEntry.requested, detail: detail
    )
    try await audit.recordIntent(intent)
    do {
      let value = try await work()
      await audit.recordOutcome(AuditEntry(
        time: Date(), deviceId: deviceId, sessionId: "", kind: .automationRule,
        byteCount: 0, result: "ok", detail: detail
      ))
      await limits?.wakePolling()
      return value
    } catch {
      let code: WireErrorCode = if case .storage = error as? AutomationStoreError {
        .adapterFailed
      } else {
        .refused
      }
      await audit.recordOutcome(AuditEntry(
        time: Date(), deviceId: deviceId, sessionId: "", kind: .automationRule,
        byteCount: 0, result: code.rawValue, detail: detail
      ))
      throw error
    }
  }

  private static func upsertAuditDetail(_ rule: AutomationRule) -> String {
    let trigger = AutomationRunner.triggerKind(rule.trigger)
    return "upsert rule=\(rule.id) trigger=\(trigger) repo=\(rule.repoPath) enabled=\(rule.enabled)"
  }

  private static func automationIDParameter(from context: TamokRequestContext) throws -> String {
    guard let raw = context.parameters.get("id")?.removingPercentEncoding,
          !raw.isEmpty, raw.count <= AutomationLimits.maxRuleIDCharacters
    else { throw HTTPError(.badRequest) }
    return raw
  }

  private static func decodeAutomationBody<T: Decodable>(_ type: T.Type, from request: Request) async throws -> T {
    guard let buffer = try? await request.body.collect(upTo: maxAutomationBodyBytes),
          let value = try? WireCoding.decoder().decode(type, from: Data(buffer.readableBytesView))
    else { throw HTTPError(.badRequest) }
    return value
  }

  private static func encodeAutomationResponse(_ work: () async throws -> some Encodable) async throws -> Response {
    do {
      let value = try await work()
      return try json(WireCoding.wireEncoder().encode(value))
    } catch let error as AutomationStoreError {
      let status: HTTPResponse.Status = switch error {
      case .notFound: .notFound
      case .validation: .unprocessableContent
      case .storage: .internalServerError
      }
      return try automationErrorResponse(status: status, message: error.message)
    } catch let error as AutomationValidationError {
      return try automationErrorResponse(status: .unprocessableContent, message: error.message)
    } catch let error as WireError {
      return try automationErrorResponse(status: .internalServerError, message: error.message)
    }
  }

  private static func automationErrorResponse(status: HTTPResponse.Status, message: String) throws -> Response {
    let body = try WireCoding.wireEncoder().encode(LocalCommand.Failure(message: message))
    return Response(
      status: status,
      headers: [.contentType: "application/json"],
      body: .init(byteBuffer: ByteBuffer(bytes: body))
    )
  }
}
