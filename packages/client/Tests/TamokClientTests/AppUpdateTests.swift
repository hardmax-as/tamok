import Foundation
import Synchronization
@testable import TamokClient
import Testing

/// What the app says about its own version, from the two answers it keeps.
@Suite(.timeLimit(.minutes(5)))
struct AppUpdateRecordTests {
  private let now = Date(timeIntervalSince1970: 1_798_000_000)
  private let ios = version("27.2")
  private let hour: TimeInterval = 3600

  private func record(
    latest: String, age: TimeInterval = 48 * 3600, minimum: String = "1.0.0", confirmed: TimeInterval = 0,
    minimumOS: String = "26.0"
  ) -> AppUpdateRecord {
    AppUpdateRecord(
      checkedAt: now - confirmed, confirmedAt: now - confirmed,
      release: AppStoreRelease(version: version(latest), releasedAt: now - age, minimumOS: version(minimumOS)),
      minimum: version(minimum)
    )
  }

  @Test func versionsCompareNumberByNumber() {
    #expect(version("1.0.10") > version("1.0.9"))
    #expect(version("1.1") > version("1.0.99"))
    #expect(version("2") > version("1.9.9"))
    #expect(version("1.1") == version("1.1.0"))
    #expect(version("1.1").hashValue == version("1.1.0").hashValue)
    #expect(!(version("1.0.9") < version("1.0.9")))
  }

  @Test(arguments: [
    "", ".", "1.", ".1", "1..2", "v1.0", "1.0-beta", " 1.0", "1.0\n", "-1", "1.0.0.0.0", "1234567", "١.٠", "1,0",
  ])
  func anythingElseIsNotAVersion(text: String) {
    #expect(AppVersion(text) == nil)
  }

  @Test func aNewVersionShowsAfterADay() {
    let fresh = record(latest: "1.0.10", age: 24 * hour - 1)
    #expect(fresh.notice(current: version("1.0.9"), system: ios, now: now) == nil)
    #expect(fresh.notice(current: version("1.0.9"), system: ios, now: now + 1) == .available(version("1.0.10")))
  }

  @Test func nothingShowsForTheSameOrANewerVersion() {
    let record = record(latest: "1.0.9", minimum: "1.0.9")
    #expect(record.notice(current: version("1.0.9"), system: ios, now: now) == nil)
    // A TestFlight build is newer than the store.
    #expect(record.notice(current: version("1.0.10"), system: ios, now: now) == nil)
    #expect(AppUpdateRecord().notice(current: version("1.0.0"), system: ios, now: now) == nil)
  }

  @Test func closingTheLineHoldsForThatVersion() {
    let nine = record(latest: "1.0.9")
    let ten = record(latest: "1.0.10")
    let current = version("1.0.8")
    #expect(nine.notice(current: current, system: ios, now: now, dismissed: version("1.0.9")) == nil)
    #expect(ten.notice(current: current, system: ios, now: now, dismissed: version("1.0.9"))
      == .available(version("1.0.10")))
    // A stale answer from Apple does not bring an older line back.
    #expect(nine.notice(current: current, system: ios, now: now, dismissed: version("1.0.10")) == nil)
  }

  @Test func aRequiredVersionBlocksAtOnceAndCannotBeClosed() {
    let record = record(latest: "1.0.10", age: 0, minimum: "1.0.9")
    let notice = record.notice(
      current: version("1.0.8"), system: ios, now: now, dismissed: version("1.0.10"), showsAvailable: false
    )
    #expect(notice == .required(version("1.0.10")))
    // At or above the minimum it is an ordinary update again.
    #expect(record.notice(current: version("1.0.9"), system: ios, now: now + 24 * hour)
      == .available(version("1.0.10")))
  }

  @Test func aMinimumAboveTheStoreIsNeverEnforced() {
    let mistake = record(latest: "1.0.9", minimum: "10.0.9")
    #expect(mistake.notice(current: version("1.0.8"), system: ios, now: now) == .available(version("1.0.9")))
    #expect(mistake.notice(current: version("1.0.9"), system: ios, now: now) == nil)
  }

  @Test func aPhoneThatCannotInstallTheUpdateHearsNothing() {
    let record = record(latest: "1.0.10", minimum: "1.0.10", minimumOS: "28.0")
    #expect(record.notice(current: version("1.0.8"), system: ios, now: now) == nil)
    #expect(record.notice(current: version("1.0.8"), system: version("28"), now: now) == .required(version("1.0.10")))
  }

  @Test func aRequirementNobodyConfirmsEndsAfterAWeek() {
    let current = version("1.0.8")
    let week = AppUpdateRecord.requirementLifetime
    let held = record(latest: "1.0.9", minimum: "1.0.9", confirmed: week - 1)
    #expect(held.notice(current: current, system: ios, now: now) == .required(version("1.0.9")))
    let lapsed = record(latest: "1.0.9", minimum: "1.0.9", confirmed: week)
    #expect(lapsed.notice(current: current, system: ios, now: now) == .available(version("1.0.9")))
    // A clock moved far back does not keep it either.
    #expect(held.notice(current: current, system: ios, now: now - 3 * week) != .required(version("1.0.9")))
  }

  @Test func theSwitchHidesTheLine() {
    #expect(record(latest: "1.0.9").notice(
      current: version("1.0.8"), system: ios, now: now, showsAvailable: false
    ) == nil)
  }

  @Test func oneCheckADay() {
    #expect(AppUpdateRecord().isCheckDue(at: now))
    let checked = AppUpdateRecord(checkedAt: now)
    #expect(!checked.isCheckDue(at: now + 24 * hour - 1))
    #expect(checked.isCheckDue(at: now + 24 * hour))
    #expect(!checked.isCheckDue(at: now - hour))
    #expect(checked.isCheckDue(at: now - 48 * hour))
  }

  @Test func theRecordSurvivesARestart() throws {
    let record = record(latest: "1.0.10", minimum: "1.0.9")
    let stored = try JSONEncoder().encode(record)
    #expect(try JSONDecoder().decode(AppUpdateRecord.self, from: stored) == record)
  }
}

/// The two requests, over an in-memory URL loader.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct AppUpdateClientTests {
  private static let lookup = """
  {"resultCount":1,"results":[{"bundleId":"com.hardmax.tamok","version":"1.0.9","minimumOsVersion":"26.0",
  "currentVersionReleaseDate":"2026-12-20T15:54:29Z","trackViewUrl":"https://example.com/not-used"}]}
  """
  private static let policy = #"{"minimum": "1.0.0"}"#

  private func check(lookup: FakeUpdateServer.Reply, policy: FakeUpdateServer.Reply) async -> AppUpdateClient.Answer? {
    FakeUpdateServer.reset(["itunes.apple.com": lookup, "tamok.dev": policy])
    let configuration = AppUpdateClient.configuration()
    configuration.protocolClasses = [FakeUpdateServer.self]
    return await AppUpdateClient(session: PrivateURLSession.make(configuration: configuration)).check()
  }

  @Test func bothAnswersMakeAResult() async {
    let answer = await check(lookup: .init(Self.lookup), policy: .init(Self.policy))
    #expect(answer == AppUpdateClient.Answer(
      release: AppStoreRelease(
        version: version("1.0.9"), releasedAt: Date(timeIntervalSince1970: 1_797_782_069), minimumOS: version("26.0")
      ),
      minimum: version("1.0.0")
    ))
  }

  /// Apple's real answer from 21 December 2026, with its long texts and lists cut short. Fails when a field the app
  /// needs is renamed or changes form in a newer copy.
  @Test func applesRealAnswerDecodes() throws {
    let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/app-store-lookup.json")
    let release = try #require(try AppUpdateClient.release(from: Data(contentsOf: file)))
    #expect(release.version == version("1.0.7"))
    #expect(release.releasedAt == Date(timeIntervalSince1970: 1_797_782_069))
    #expect(release.minimumOS == version("26.0"))
  }

  @Test func theRequestsSayNothingAboutThePhone() async {
    _ = await check(lookup: .init(Self.lookup), policy: .init(Self.policy))
    let requests = FakeUpdateServer.requests
    #expect(Set(requests.compactMap(\.url?.absoluteString)) == [
      "https://itunes.apple.com/lookup?id=6840112966", "https://tamok.dev/ios-version.json",
    ])
    #expect(requests.count == 2)
    for request in requests {
      #expect(request.httpMethod == "GET")
      #expect(request.httpBody == nil && request.httpBodyStream == nil)
      let headers = request.allHTTPHeaderFields ?? [:]
      #expect(Set(headers.keys).isSubset(of: ["User-Agent", "Accept-Language", "Accept", "Accept-Encoding"]))
      #expect(headers["User-Agent"] == "Tamok")
      #expect(headers["Accept-Language"] == "en")
    }
    let configuration = AppUpdateClient.configuration()
    let session = PrivateURLSession.make(configuration: configuration)
    #expect(session.configuration.httpCookieStorage == nil)
    #expect(session.configuration.urlCache == nil)
    #expect(session.configuration.timeoutIntervalForResource == AppUpdateClient.timeout)
  }

  @Test func oneMissingAnswerIsNoResult() async {
    #expect(await check(lookup: .init(Self.lookup), policy: .init("", status: 404)) == nil)
    #expect(await check(lookup: .init(Self.lookup, status: 503), policy: .init(Self.policy)) == nil)
    #expect(await check(lookup: .init(Self.lookup), policy: .init(Self.policy, fails: true)) == nil)
  }

  @Test(arguments: [
    "", "{}", "[]", "<html>", #"{"minimum": 1}"#, #"{"minimum": "latest"}"#, #"{"minimum": null}"#, #"{"minimum": ""}"#,
  ])
  func aMalformedMinimumIsNoResult(policy: String) async {
    #expect(await check(lookup: .init(Self.lookup), policy: .init(policy)) == nil)
  }

  @Test(arguments: [
    ("1.0.9", "soon"), ("2026-12-20T15:54:29Z", "yesterday"), ("com.hardmax.tamok", "com.example.other"),
    (#""minimumOsVersion":"26.0","#, ""),
  ])
  func aMalformedReleaseIsNoResult(part: String, replacement: String) async {
    let lookup = Self.lookup.replacingOccurrences(of: part, with: replacement)
    #expect(lookup != Self.lookup)
    #expect(await check(lookup: .init(lookup), policy: .init(Self.policy)) == nil)
  }

  @Test func anAppTheStoreDoesNotListIsNoResult() async {
    #expect(await check(lookup: .init(#"{"resultCount":0,"results":[]}"#), policy: .init(Self.policy)) == nil)
  }

  /// Valid JSON with padding, so only its size is wrong.
  @Test(arguments: [true, false])
  func anOversizedAnswerIsNoResult(declaresLength: Bool) async {
    let padding = String(repeating: " ", count: AppUpdateClient.minimumByteLimit)
    #expect(await check(
      lookup: .init(Self.lookup), policy: .init(Self.policy + padding, declaresLength: declaresLength)
    ) == nil)
    let large = String(repeating: " ", count: AppUpdateClient.releaseByteLimit)
    #expect(await check(
      lookup: .init(Self.lookup + large, declaresLength: declaresLength), policy: .init(Self.policy)
    ) == nil)
  }
}

private func version(_ text: String) -> AppVersion {
  guard let version = AppVersion(text) else { preconditionFailure("not a version: \(text)") }
  return version
}

/// Answers by host name and remembers what was asked.
final nonisolated class FakeUpdateServer: URLProtocol {
  struct Reply {
    var body: String
    var status: Int
    var declaresLength: Bool
    var fails: Bool

    init(_ body: String, status: Int = 200, declaresLength: Bool = true, fails: Bool = false) {
      self.body = body
      self.status = status
      self.declaresLength = declaresLength
      self.fails = fails
    }
  }

  private static let state = Mutex<(replies: [String: Reply], requests: [URLRequest])>(([:], []))

  static var requests: [URLRequest] {
    state.withLock { $0.requests }
  }

  static func reset(_ replies: [String: Reply]) {
    state.withLock { $0 = (replies, []) }
  }

  override static func canInit(with _: URLRequest) -> Bool {
    true
  }

  override static func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    let reply = Self.state.withLock { state in
      state.requests.append(request)
      return request.url?.host().flatMap { state.replies[$0] }
    }
    guard let url = request.url, let reply, !reply.fails else {
      client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
      return
    }
    let data = Data(reply.body.utf8)
    let headers = reply.declaresLength ? ["Content-Length": "\(data.count)"] : [:]
    if let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: headers) {
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }
    client?.urlProtocol(self, didLoad: data)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
