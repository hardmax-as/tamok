#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix

enum OpenCodeHTTP {
  private typealias Connection = NIOAsyncChannel<NIOHTTPClientResponseFull, HTTPClientRequestPart>

  struct Endpoint: Sendable {
    let host: String
    let port: Int
    let pid: Int32
    let credentials: OpenCodeCredentials

    var isIPv6: Bool {
      host == "[::1]" || host == "::1"
    }

    var hostHeader: String {
      "\(isIPv6 ? "[::1]" : "127.0.0.1"):\(port)"
    }
  }

  static func read(_ route: String, endpoint: Endpoint) async throws -> Data {
    try await send(method: .GET, route: route, body: nil, endpoint: endpoint)
  }

  static func post(_ route: String, body: Data?, endpoint: Endpoint) async throws -> Data {
    try await send(method: .POST, route: route, body: body, endpoint: endpoint)
  }

  private static func send(
    method: HTTPMethod,
    route: String,
    body: Data?,
    endpoint: Endpoint
  ) async throws -> Data {
    let address = try SocketAddress(ipAddress: endpoint.isIPv6 ? "::1" : "127.0.0.1", port: endpoint.port)
    let connection = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
      .connectTimeout(.seconds(2))
      .connect(to: address) { channel in
        channel.eventLoop.makeCompletedFuture {
          try channel.pipeline.syncOperations.addHTTPClientHandlers()
          try channel.pipeline.syncOperations
            .addHandler(NIOHTTPClientResponseAggregator(maxContentLength: 2 * 1024 * 1024))
          return try Connection(wrappingChannelSynchronously: channel)
        }
      }
    let channel = connection.channel
    let timeout = channel.eventLoop.scheduleTask(in: .seconds(3)) { channel.close(promise: nil) }
    defer { timeout.cancel() }
    return try await connection.executeThenClose { inbound, outbound in
      try await verifyPeer(channel: channel, endpoint: endpoint)
      let headers = makeHeaders(method: method, body: body, endpoint: endpoint)
      try await outbound.write(.head(.init(version: .http1_1, method: method, uri: route, headers: headers)))
      if let body, !body.isEmpty {
        var buffer = channel.allocator.buffer(capacity: body.count)
        buffer.writeBytes(body)
        try await outbound.write(.body(.byteBuffer(buffer)))
      }
      try await outbound.write(.end(nil))
      var iterator = inbound.makeAsyncIterator()
      guard let reply = try await iterator.next() else { throw URLError(.badServerResponse) }
      return try parseReply(reply, method: method)
    }
  }

  private static func verifyPeer(channel: any Channel, endpoint: Endpoint) async throws {
    guard let localPort = channel.localAddress?.port else { throw URLError(.cannotConnectToHost) }
    // accept() can lag behind connect(). Inspect the peer of this connection before its first byte.
    let deadline = ContinuousClock.now + .milliseconds(300)
    while !OpenCodePeer.owns(pid: endpoint.pid, port: endpoint.port, clientPort: localPort, ipv6: endpoint.isIPv6) {
      guard ContinuousClock.now < deadline else { throw URLError(.userAuthenticationRequired) }
      try await Task.sleep(for: .milliseconds(15))
    }
  }

  private static func makeHeaders(method: HTTPMethod, body: Data?, endpoint: Endpoint) -> HTTPHeaders {
    var headers: HTTPHeaders = [
      "Host": endpoint.hostHeader, "Accept": "application/json",
      "Authorization": endpoint.credentials.authorization, "Connection": "close",
    ]
    if let body {
      headers.add(name: "Content-Type", value: "application/json")
      headers.add(name: "Content-Length", value: String(body.count))
    } else if method == .POST {
      headers.add(name: "Content-Length", value: "0")
    }
    return headers
  }

  private static func parseReply(_ reply: NIOHTTPClientResponseFull, method: HTTPMethod) throws -> Data {
    let okStatuses: Set<HTTPResponseStatus> = method == .GET ? [.ok] : [.ok, .created, .accepted, .noContent]
    guard okStatuses.contains(reply.head.status) else { throw URLError(.badServerResponse) }
    if reply.head.status == .noContent {
      return Data()
    }
    guard reply.head.headers.first(name: "content-type")?.split(separator: ";").first?
      .lowercased() == "application/json",
      let responseBody = reply.body
    else { throw URLError(.badServerResponse) }
    return Data(responseBody.readableBytesView)
  }
}

private enum OpenCodePeer {
  static func owns(pid: Int32, port: Int, clientPort: Int, ipv6: Bool) -> Bool {
    #if os(macOS)
      let stride = MemoryLayout<proc_fdinfo>.stride
      let size = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0))
      guard size > 0, size <= 8192 * stride else { return false }
      var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: size / stride + 16)
      let bytes = descriptors.withUnsafeMutableBytes { buffer in
        proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, Int32(buffer.count))
      }
      for fd in descriptors.prefix(max(0, Int(bytes) / stride)) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
        var socket = socket_fdinfo()
        let length = Int32(MemoryLayout.size(ofValue: socket))
        guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socket, length) == length,
              socket.psi.soi_kind == SOCKINFO_TCP else { continue }
        let tcp = socket.psi.soi_proto.pri_tcp
        let endpoints = tcp.tcpsi_ini
        guard tcp.tcpsi_state == TSI_S_ESTABLISHED,
              endpoints.insi_lport == Int32(UInt16(port).bigEndian),
              endpoints.insi_fport == Int32(UInt16(clientPort).bigEndian) else { continue }
        if ipv6 {
          let local = endpoints.insi_laddr.ina_6
          let peer = endpoints.insi_faddr.ina_6
          if endpoints.insi_vflag & UInt8(INI_IPV6) != 0, isLoopback(local), isLoopback(peer) {
            return true
          }
        } else {
          let loopback = UInt32(INADDR_LOOPBACK).bigEndian
          if endpoints.insi_vflag & UInt8(INI_IPV4) != 0, endpoints.insi_laddr.ina_46.i46a_addr4.s_addr == loopback,
             endpoints.insi_faddr.ina_46.i46a_addr4.s_addr == loopback
          {
            return true
          }
        }
      }
      return false
    #elseif os(Linux)
      return LinuxProcessTable.ownsLoopbackTCPSocket(pid: pid, port: port, clientPort: clientPort, ipv6: ipv6)
    #else
      _ = (pid, port, clientPort, ipv6)
      return false
    #endif
  }

  #if os(macOS)
    private static func isLoopback(_ address: in6_addr) -> Bool {
      withUnsafeBytes(of: address) { bytes in
        bytes.last == 1 && bytes.dropLast().allSatisfy { $0 == 0 }
      }
    }
  #endif
}
