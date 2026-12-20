import Foundation
import Hummingbird
import TamokProtocol

/// Authenticated HTTP endpoints for cross-host session handoff (`POST /v1/handoff/export` and `/v1/handoff/import`).
extension HostServer {
  private static let maxHandoffExportRequestBytes = 64 * 1024

  func addHandoffRoutes(to router: Router<TamokRequestContext>) {
    router.post("/v1/handoff/export") { request, context -> Response in
      try checkClientPeer(request, context)
      guard request.headers[HeaderNames.origin] == nil else { throw HTTPError(.forbidden) }
      let device = try await authenticateDevice(request)
      let body = try await Self.decodeHandoffBody(
        HandoffExportRequest.self, from: request, maxBytes: Self.maxHandoffExportRequestBytes
      )
      return try await Self.encodeHandoffResponse {
        try await handoff.export(body, deviceId: device.id)
      }
    }

    router.post("/v1/handoff/import") { request, context -> Response in
      try checkClientPeer(request, context)
      guard request.headers[HeaderNames.origin] == nil else { throw HTTPError(.forbidden) }
      let device = try await authenticateDevice(request)
      let body = try await Self.decodeHandoffBody(
        HandoffImportRequest.self, from: request, maxBytes: SessionHandoffLimits.maxRequestBodyBytes
      )
      return try await Self.encodeHandoffResponse {
        try await handoff.importHandoff(body, deviceId: device.id)
      }
    }
  }

  private static func decodeHandoffBody<T: Decodable>(
    _ type: T.Type,
    from request: Request,
    maxBytes: Int
  ) async throws -> T {
    let buffer: ByteBuffer
    do {
      buffer = try await request.body.collect(upTo: maxBytes)
    } catch {
      throw HTTPError(.contentTooLarge)
    }
    guard let value = try? WireCoding.decoder().decode(type, from: Data(buffer.readableBytesView)) else {
      throw HTTPError(.badRequest)
    }
    return value
  }

  private static func encodeHandoffResponse(_ work: () async throws -> some Encodable) async throws -> Response {
    do {
      let value = try await work()
      return try json(WireCoding.wireEncoder().encode(value))
    } catch let error as SessionHandoffError {
      let status: HTTPResponse.Status = switch error {
      case .validation: .unprocessableContent
      case .payloadTooLarge: .contentTooLarge
      case .notFound: .notFound
      case .refused: .forbidden
      case .conflict: .conflict
      case .gitFailed: .internalServerError
      }
      return try handoffErrorResponse(status: status, message: error.message)
    } catch let error as SessionHandoffValidationError {
      return try handoffErrorResponse(status: .unprocessableContent, message: error.message)
    }
  }

  private static func handoffErrorResponse(status: HTTPResponse.Status, message: String) throws -> Response {
    let body = try WireCoding.wireEncoder().encode(LocalCommand.Failure(message: message))
    return Response(
      status: status,
      headers: [.contentType: "application/json"],
      body: .init(byteBuffer: ByteBuffer(bytes: body))
    )
  }
}
