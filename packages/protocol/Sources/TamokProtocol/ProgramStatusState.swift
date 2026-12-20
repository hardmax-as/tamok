/// OSC 7501 states, shared by the host parser and Workspace's local terminal delegate.
public enum ProgramStatusState: String, Sendable {
  case idle, working, done, blocked, error, clear

  public enum Kind: String, Sendable {
    case permission, question, auth
  }

  public var urgency: Int {
    switch self {
    case .blocked: 5
    case .working: 4
    case .error: 3
    case .done: 2
    case .idle: 1
    case .clear: 0
    }
  }

  public func sessionState(kind: Kind?) -> SessionState {
    switch self {
    case .idle, .done, .clear: .idle
    case .working: .working
    case .error: .failed
    case .blocked:
      switch kind {
      case .permission: .needsYou(reason: .permission)
      case .question: .needsYou(reason: .question)
      case .auth, nil: .needsYou(reason: .input)
      }
    }
  }
}
