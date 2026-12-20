#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// Read the running service's registration. Invoking the CLI for discovery could launch a new service.
struct OpenCodeService: Equatable, Sendable {
  let base: URL
  let credentials: OpenCodeCredentials
  private let pid: Int32

  struct Registration: Decodable {
    let url: String
    let password: String
    let version: String
    let pid: Int32
  }

  init?(_ registration: Registration) {
    guard registration.version.hasPrefix("2."), registration.pid > 0,
          !registration.password.isEmpty, registration.password.utf8.count <= 1024,
          let parts = URLComponents(string: registration.url), parts.scheme == "http",
          ["127.0.0.1", "[::1]", "localhost"].contains(parts.host),
          let port = parts.port, (1 ... 65535).contains(port),
          parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
          parts.path.isEmpty || parts.path == "/" else { return nil }
    var local = URLComponents()
    local.scheme = "http"
    local.host = parts.host == "[::1]" ? "[::1]" : "127.0.0.1"
    local.port = port
    guard let base = local.url else { return nil }
    self.base = base
    credentials = OpenCodeCredentials(password: registration.password)
    pid = registration.pid
  }

  static func current(
    root: String = ProcessInfo.processInfo.environment["XDG_STATE_HOME"] ?? NSHomeDirectory() + "/.local/state"
  ) -> Self? {
    // Resolve aliases in the operator-selected state root (such as /var on macOS).
    guard root.hasPrefix("/"), let canonical = FileAccessPolicy.realPath(root) else { return nil }
    let fd = PlatformFile.openNoFollowAny(
      canonical + "/opencode/service.json",
      flags: O_RDONLY | O_CLOEXEC | O_NONBLOCK
    )
    guard fd >= 0 else { return nil }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
          info.st_uid == geteuid(), (1 ... 8192).contains(info.st_size),
          let bytes = try? file.read(upToCount: 8193), bytes.count == info.st_size,
          let record = try? JSONDecoder().decode(Registration.self, from: bytes),
          record.pid > 0, kill(record.pid, 0) == 0 else { return nil }
    return Self(record)
  }

  func isAvailable() async -> Bool {
    struct Info: Decodable {
      let pid: Int32
      let version: String
    }

    guard let data = try? await read("/api/info"), let info = try? JSONDecoder().decode(Info.self, from: data)
    else { return false }
    return info.pid == pid && info.version.hasPrefix("2.")
  }

  func read(_ route: String) async throws -> Data {
    let endpoint = try verifiedEndpoint(for: route)
    return try await OpenCodeHTTP.read(route, endpoint: endpoint)
  }

  func post(_ route: String, body: Data? = nil) async throws -> Data {
    let endpoint = try verifiedEndpoint(for: route)
    return try await OpenCodeHTTP.post(route, body: body, endpoint: endpoint)
  }

  private func verifiedEndpoint(for route: String) throws -> OpenCodeHTTP.Endpoint {
    guard route.hasPrefix("/api/"), route.utf8.allSatisfy({ (33 ... 126).contains($0) }),
          let host = base.host(percentEncoded: false), let port = base.port else { throw URLError(.badURL) }
    return OpenCodeHTTP.Endpoint(host: host, port: port, pid: pid, credentials: credentials)
  }
}
