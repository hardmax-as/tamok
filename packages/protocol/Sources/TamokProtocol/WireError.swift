import Foundation

public enum WireErrorCode: String, Codable, Equatable, Sendable {
  case unsupportedVersion
  case unauthorized
  case notPaired
  case unknownSession
  case notSupported
  case stalePrompt
  case rateLimited
  case tooLarge
  case adapterFailed
  /// A commit or push the host will not run as asked (conflicts, nothing selected, detached HEAD). TAM-23.
  case refused
  /// A commit or push on the default branch without `confirmDefaultBranch`. TAM-23.
  case needsConfirmation
}

public struct WireError: Codable, Equatable, Error, Sendable {
  public var code: WireErrorCode
  /// Present only when the host offers to cancel this timed-out resume attempt.
  public var resumeClaimToCancel: UUID?
  public var previewRefusal: FilePreviewRefusal?
  /// For the whole request: true confirms zero session input, false records some input, nil leaves it unspecified.
  public var noSessionInput: Bool?
  public var message: String

  public init(code: WireErrorCode, message: String, noSessionInput: Bool? = nil) {
    self.noSessionInput = noSessionInput
    self.code = code
    self.message = message
  }
}
