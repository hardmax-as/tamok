import Foundation

/// A model server's read-only inventory on one Mac (TAM-66).
public struct LocalModelServer: Codable, Equatable, Sendable {
  public enum Provider: String, Codable, CaseIterable, Sendable {
    case ollama, lmStudio, mlx, llamaCpp

    public var displayName: String {
      switch self {
      case .ollama: "Ollama"
      case .lmStudio: "LM Studio"
      case .mlx: "MLX-compatible server"
      case .llamaCpp: "llama.cpp"
      }
    }

    public var defaultPort: Int {
      switch self {
      case .ollama: 11434
      case .lmStudio: 1234
      case .mlx: 8080
      case .llamaCpp: 8081
      }
    }

    public var defaultBaseURL: String {
      "http://127.0.0.1:\(defaultPort)"
    }
  }

  public enum State: String, Codable, Sendable {
    case loaded, installed, available
  }

  public struct Model: Codable, Equatable, Sendable {
    public var name: String
    public var state: State
    public var sizeBytes: UInt64?
    public var vramBytes: UInt64?
    public var expiresAt: Date?

    public init(
      _ name: String,
      state: State,
      sizeBytes: UInt64? = nil,
      vramBytes: UInt64? = nil,
      expiresAt: Date? = nil
    ) {
      self.name = name
      self.state = state
      self.sizeBytes = sizeBytes
      self.vramBytes = vramBytes
      self.expiresAt = expiresAt
    }
  }

  public let provider: Provider
  public let models: [Model]
  public let truncated: Bool
  public static let maxModels = 48

  public init(provider: Provider, models: [Model], truncated: Bool = false) {
    self.provider = provider
    var seen: Set<String> = []
    let valid = models.filter {
      !$0.name.isEmpty && $0.name.utf8.count <= 192 &&
        !$0.name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) } &&
        seen.insert($0.name).inserted
    }
    self.models = Array(valid.prefix(Self.maxModels))
    self.truncated = truncated || valid.count > Self.maxModels
  }
}
