import Foundation
import TamokProtocol
#if canImport(CryptoKit)
  import CryptoKit
#elseif canImport(Crypto)
  import Crypto
#endif
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

extension NjunisInstaller {
  static func liveFetchManifest(_ url: URL) async throws -> Data {
    #if os(macOS)
      let delegate = SameOriginHTTPSRedirectDelegate(allowedHost: NjunisInstallConstants.allowedReleaseHost)
      let session = ephemeralSession(timeout: 15, resourceTimeout: 30, delegate: delegate)
      defer { session.invalidateAndCancel() }
      var request = URLRequest(url: url, timeoutInterval: 15)
      request.setValue("application/json", forHTTPHeaderField: "Accept")
      request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
      let (bytes, response) = try await session.bytes(for: request)
      guard let http = response as? HTTPURLResponse, http.statusCode == 200,
            response.expectedContentLength <= Int64(NjunisInstallConstants.maxManifestBytes)
      else { throw NjunisInstallError.manifestFetchFailed }
      var data = Data()
      for try await byte in bytes {
        data.append(byte)
        if data.count > NjunisInstallConstants.maxManifestBytes {
          throw NjunisInstallError.manifestFetchFailed
        }
      }
      return data
    #else
      throw NjunisInstallError.manifestFetchFailed
    #endif
  }

  static func liveDownloadArchive(
    _ url: URL,
    expectedSize: Int,
    destination: URL
  ) async throws -> (bytes: Int, sha256: String) {
    #if os(macOS)
      let delegate = SameOriginHTTPSRedirectDelegate(allowedHost: NjunisInstallConstants.allowedReleaseHost)
      let session = ephemeralSession(timeout: 30, resourceTimeout: 300, delegate: delegate)
      defer { session.invalidateAndCancel() }
      var request = URLRequest(url: url, timeoutInterval: 30)
      request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
      let (bytes, response) = try await session.bytes(for: request)
      guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
        throw NjunisInstallError.downloadFailed
      }
      if response.expectedContentLength > 0, response.expectedContentLength != Int64(expectedSize) {
        throw NjunisInstallError.sizeMismatch(expected: expectedSize, actual: Int(response.expectedContentLength))
      }
      return try await streamVerifiedBytes(bytes, expectedSize: expectedSize, destination: destination)
    #else
      throw NjunisInstallError.downloadFailed
    #endif
  }

  #if os(macOS)
    private static func streamVerifiedBytes(
      _ bytes: URLSession.AsyncBytes,
      expectedSize: Int,
      destination: URL
    ) async throws -> (bytes: Int, sha256: String) {
      FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600])
      let handle = try FileHandle(forWritingTo: destination)
      defer { try? handle.close() }
      var hasher = SHA256()
      var total = 0
      var chunk: [UInt8] = []
      chunk.reserveCapacity(64 * 1024)
      for try await byte in bytes {
        total += 1
        if total > expectedSize {
          throw NjunisInstallError.sizeMismatch(expected: expectedSize, actual: total)
        }
        chunk.append(byte)
        if chunk.count >= 64 * 1024 {
          let data = Data(chunk)
          hasher.update(data: data)
          try handle.write(contentsOf: data)
          chunk.removeAll(keepingCapacity: true)
        }
      }
      if !chunk.isEmpty {
        let data = Data(chunk)
        hasher.update(data: data)
        try handle.write(contentsOf: data)
      }
      return (total, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    private static func ephemeralSession(
      timeout: TimeInterval,
      resourceTimeout: TimeInterval,
      delegate: URLSessionTaskDelegate
    ) -> URLSession {
      let config = URLSessionConfiguration.ephemeral
      config.timeoutIntervalForRequest = timeout
      config.timeoutIntervalForResource = resourceTimeout
      config.httpCookieStorage = nil
      config.urlCache = nil
      return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }
  #endif
}

#if os(macOS)
  /// Refuses HTTP redirects off the pinned HTTPS release host.
  private final class SameOriginHTTPSRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let allowedHost: String

    init(allowedHost: String) {
      self.allowedHost = allowedHost
    }

    func urlSession(
      _: URLSession,
      task _: URLSessionTask,
      willPerformHTTPRedirection _: HTTPURLResponse,
      newRequest request: URLRequest,
      completionHandler: @escaping (URLRequest?) -> Void
    ) {
      guard let url = request.url,
            url.scheme?.lowercased() == "https",
            url.host?.lowercased() == allowedHost
      else {
        completionHandler(nil)
        return
      }
      completionHandler(request)
    }
  }
#endif
