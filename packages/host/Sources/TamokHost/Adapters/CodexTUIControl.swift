import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket

/// Read metadata only on Codex's well-known local control socket. Reported origins are never opened.
enum CodexTUIControl {
  private typealias Socket = NIOAsyncChannel<WebSocketFrame, WebSocketFrame>

  static func read(_ base: URL) async -> CodexTUIInventory {
    let path = base.appending(path: "app-server-control/app-server-control.sock").path
    guard FileManager.default.fileExists(atPath: path) else { return .init() }
    do {
      let upgrade: EventLoopFuture<Socket> = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .connectTimeout(.seconds(1)).connect(unixDomainSocketPath: path) { channel in
          let timeout = channel.eventLoop.scheduleTask(in: .seconds(3)) { channel.close(promise: nil) }
          channel.closeFuture.whenComplete { _ in timeout.cancel() }
          return channel.eventLoop.makeCompletedFuture {
            let upgrader = NIOTypedWebSocketClientUpgrader<Socket>(maxFrameSize: 512 * 1024) { channel, _ in
              channel.eventLoop.makeCompletedFuture { try Socket(wrappingChannelSynchronously: channel) }
            }
            let head = HTTPRequestHead(version: .http1_1, method: .GET, uri: "/", headers: ["Host": "localhost"])
            return try channel.pipeline.syncOperations.configureUpgradableHTTPClientPipeline(configuration: .init(
              upgradeConfiguration: .init(upgradeRequestHead: head, upgraders: [upgrader]) { channel in
                channel.eventLoop.makeFailedFuture(URLError(.badServerResponse))
              }
            ))
          }
        }
      let socket = try await upgrade.get()
      return try await socket.executeThenClose { inbound, outbound in
        var rpc = RPC(iterator: inbound.makeAsyncIterator(), writer: outbound)
        _ = try await rpc.call("initialize", [
          "clientInfo": .object(["name": .string("tamok_metadata"), "version": .string("1")]),
          "capabilities": .object(["experimentalApi": .bool(true)]),
        ])
        try await rpc.send(["method": .string("initialized")])
        return try await inventory(using: &rpc)
      }
    } catch {
      return .init()
    }
  }

  static func inventory(using rpc: inout some CodexTUIMetadataRPC) async throws -> CodexTUIInventory {
    let limit = ["limit": JSONValue.number(Double(CodexTUIInventory.limit))]
    let ids = try await CodexTUIInventory.threadIDs(rpc.call("thread/loaded/list", limit))
    let first = try await registrations(for: ids, using: &rpc)
    guard try await CodexTUIInventory.threadIDs(rpc.call("thread/loaded/list", limit)) == ids,
          try await registrations(for: ids, using: &rpc) == first,
          try await CodexTUIInventory.threadIDs(rpc.call("thread/loaded/list", limit)) == ids
    else {
      throw URLError(.badServerResponse)
    }
    return first
  }

  private static func registrations(
    for ids: Set<String>, using rpc: inout some CodexTUIMetadataRPC
  ) async throws -> CodexTUIInventory {
    var inventory = CodexTUIInventory()
    for id in ids {
      let page = try await rpc.call("mcpServerStatus/list", [
        "threadId": .string(id), "serverName": .string("codex_tui"),
        "detail": .string("toolsAndAuthOnly"), "limit": .number(2),
      ])
      try inventory.record(page, thread: id)
    }
    return inventory
  }

  private struct RPC: CodexTUIMetadataRPC {
    var iterator: NIOAsyncChannelInboundStream<WebSocketFrame>.AsyncIterator
    let writer: NIOAsyncChannelOutboundWriter<WebSocketFrame>
    var sequence = 0

    func send(_ message: [String: JSONValue]) async throws {
      let data = try JSONEncoder().encode(message)
      try await writer.write(.init(fin: true, opcode: .text, maskKey: .random(), data: ByteBuffer(bytes: data)))
    }

    mutating func call(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
      sequence += 1
      let id = JSONValue.number(Double(sequence))
      try await send(["id": id, "method": .string(method), "params": .object(params)])
      for _ in 0 ..< 8 {
        guard let frame = try await iterator.next(), frame.fin, frame.opcode == .text else {
          throw URLError(.badServerResponse)
        }
        let response = try JSONDecoder().decode(JSONValue.self, from: Data(frame.data.readableBytesView))
        if response["id"] == nil, response["method"]?.stringValue != nil {
          continue
        }
        guard response["id"] == id, response["error"] == nil, let result = response["result"] else {
          throw URLError(.badServerResponse)
        }
        return result
      }
      throw URLError(.badServerResponse)
    }
  }
}

protocol CodexTUIMetadataRPC {
  mutating func call(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue
}
