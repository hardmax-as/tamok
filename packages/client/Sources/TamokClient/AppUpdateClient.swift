import Foundation

/// Asks Apple for the newest version and tamok.dev for the required one: two plain GET requests to fixed addresses.
/// They carry nothing about the user, the sessions, the Macs or the phone.
public nonisolated struct AppUpdateClient: Sendable {
  public struct Answer: Equatable, Sendable {
    public var release: AppStoreRelease
    public var minimum: AppVersion

    public init(release: AppStoreRelease, minimum: AppVersion) {
      self.release = release
      self.minimum = minimum
    }
  }

  public static let appID = 6_840_112_966
  public static let bundleID = "com.hardmax.tamok"
  static let releaseAddress = "https://itunes.apple.com/lookup?id=\(appID)"
  static let minimumAddress = "https://tamok.dev/ios-version.json"
  /// The App Store page of the app. Fixed: the address in Apple's answer is not used.
  public static let storePage = URL(string: "https://apps.apple.com/app/id\(appID)")

  /// Apple's answer is about 10 KB, most of it the description and screenshot addresses.
  static let releaseByteLimit = 256 * 1024
  static let minimumByteLimit = 4 * 1024
  static let timeout: TimeInterval = 10

  private let session: URLSession

  /// Pass a session only if it also refuses redirects (see ``PrivateURLSession``).
  public init(session: URLSession = PrivateURLSession.make(configuration: Self.configuration())) {
    self.session = session
  }

  /// In-memory only, and at most `timeout` for the whole answer. The two standard headers that would tell about the
  /// phone (its iOS build and its languages) are the same for everyone.
  public static func configuration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = timeout
    configuration.timeoutIntervalForResource = timeout
    configuration.httpAdditionalHeaders = ["User-Agent": "Tamok", "Accept-Language": "en"]
    return configuration
  }

  /// Both answers, or nil when either is missing, malformed, too large or late.
  public func check() async -> Answer? {
    async let releaseData = body(of: Self.releaseAddress, limit: Self.releaseByteLimit)
    async let minimumData = body(of: Self.minimumAddress, limit: Self.minimumByteLimit)
    guard let release = await releaseData.flatMap(Self.release(from:)),
          let minimum = await minimumData.flatMap(Self.minimum(from:))
    else { return nil }
    return Answer(release: release, minimum: minimum)
  }

  private func body(of address: String, limit: Int) async -> Data? {
    guard let url = URL(string: address), let (bytes, response) = try? await session.bytes(from: url) else {
      return nil
    }
    defer { bytes.task.cancel() }
    guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength <= Int64(limit) else {
      return nil
    }
    var data = Data()
    do {
      for try await byte in bytes {
        guard data.count < limit else { return nil }
        data.append(byte)
      }
    } catch {
      return nil
    }
    return data
  }

  static func release(from data: Data) -> AppStoreRelease? {
    struct App: Decodable {
      var bundleId: String
      var version: AppVersion
      var currentVersionReleaseDate: Date
      var minimumOsVersion: AppVersion
    }
    struct Lookup: Decodable {
      var results: [App]
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard data.count <= releaseByteLimit, let lookup = try? decoder.decode(Lookup.self, from: data),
          lookup.results.count == 1, let app = lookup.results.first, app.bundleId == bundleID
    else { return nil }
    return AppStoreRelease(
      version: app.version, releasedAt: app.currentVersionReleaseDate, minimumOS: app.minimumOsVersion
    )
  }

  static func minimum(from data: Data) -> AppVersion? {
    struct Policy: Decodable {
      var minimum: AppVersion
    }
    guard data.count <= minimumByteLimit else { return nil }
    return try? JSONDecoder().decode(Policy.self, from: data).minimum
  }
}
