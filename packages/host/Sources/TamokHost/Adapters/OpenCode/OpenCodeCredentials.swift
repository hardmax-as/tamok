import Foundation

struct OpenCodeCredentials: Equatable, Sendable {
  private let password: String
  private let token: String

  init(password: String) {
    self.password = password
    token = Data(("opencode:" + password).utf8).base64EncodedString()
  }

  var authorization: String {
    "Basic " + token
  }

  func redact(_ value: String) -> String {
    guard containsSecret(value) else { return value }
    let clean = value.replacingOccurrences(of: authorization, with: "[redacted]")
      .replacingOccurrences(of: token, with: "[redacted]")
      .replacingOccurrences(of: password, with: "[redacted]")
    return containsSecret(clean) ? "" : clean
  }

  func containsSecret(_ value: String) -> Bool {
    value.contains(password) || value.contains(token)
  }
}
