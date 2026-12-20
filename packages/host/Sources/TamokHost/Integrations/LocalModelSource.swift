import Foundation
import TamokProtocol

/// Samples only on a panel read. Simultaneous viewers share one scan, cached for 15 seconds across connections.
actor LocalModelSource {
  typealias Read = @Sendable (LocalModelEndpoint) async throws -> Data
  private let read: Read
  private let now: @Sendable () -> ContinuousClock.Instant
  private var cached: (until: ContinuousClock.Instant, servers: [LocalModelServer])?
  private var pending: Task<[LocalModelServer], Never>?

  init(read: Read? = nil, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
    let http = LocalModelHTTP()
    self.read = read ?? { try await http.get($0) }
    self.now = now
  }

  func sample() async -> [LocalModelServer] {
    if let cached, now() < cached.until {
      return cached.servers
    }
    if let pending {
      return await pending.value
    }
    let task = Task { [read] in
      let probe = Probe(read: read)
      async let ollama = probe.ollama()
      async let studio = probe.studio()
      async let mlx = probe.mlx()
      async let llamaCpp = probe.llamaCpp()
      return await [ollama, studio, mlx, llamaCpp].compactMap(\.self)
    }
    pending = task
    let servers = await task.value
    cached = (now().advanced(by: .seconds(15)), servers)
    pending = nil
    return servers
  }
}

private struct Probe {
  let read: LocalModelSource.Read

  func get<T: Decodable>(_ endpoint: LocalModelEndpoint, as _: T.Type) async -> T? {
    guard let data = try? await read(endpoint), data.count <= LocalModelHTTP.maxBytes else { return nil }
    return try? JSONDecoder().decode(T.self, from: data)
  }

  func ollama() async -> LocalModelServer? {
    async let running = get(.running, as: OllamaModels.self)
    async let tags = get(.installed, as: OllamaModels.self)
    let (ps, installed) = await (running, tags)
    guard ps != nil || installed != nil else { return nil }
    let loaded = (ps?.models ?? []).map { item in
      LocalModelServer.Model(
        item.name,
        state: .loaded,
        sizeBytes: item.size,
        vramBytes: item.size_vram,
        expiresAt: item.expires_at.flatMap { try? Date($0, strategy: .iso8601) }
      )
    }
    let others = (installed?.models ?? [])
      .map { LocalModelServer.Model($0.name, state: .installed, sizeBytes: $0.size) }
    return LocalModelServer(provider: .ollama, models: loaded + others)
  }

  func studio() async -> LocalModelServer? {
    guard let list = await get(.studio, as: CompatibleModels.self), list.object == "list" else { return nil }
    let details = await get(.studioDetails, as: StudioModels.self)
    var loaded: [LocalModelServer.Model] = []
    var installed: [LocalModelServer.Model] = []
    for model in details?.models ?? [] {
      if model.loaded_instances.isEmpty {
        installed.append(.init(model.key, state: .installed, sizeBytes: model.size_bytes))
      } else {
        loaded += model.loaded_instances.map { .init($0.id, state: .loaded, sizeBytes: model.size_bytes) }
      }
    }
    let available = list.data.map { LocalModelServer.Model($0.id, state: .available) }
    return LocalModelServer(provider: .lmStudio, models: loaded + installed + available)
  }

  func mlx() async -> LocalModelServer? {
    guard let list = await get(.mlx, as: CompatibleModels.self), list.object == "list" else { return nil }
    let models = list.data.map { item in
      // mlx_lm.server also lists absolute paths for local models. The panel only needs the model name.
      let name = item.id.hasPrefix("/") ? URL(filePath: item.id).lastPathComponent : item.id
      return LocalModelServer.Model(name, state: .available)
    }
    return LocalModelServer(provider: .mlx, models: models)
  }

  func llamaCpp() async -> LocalModelServer? {
    guard let list = await get(.llamaCpp, as: CompatibleModels.self), list.object == "list" else { return nil }
    let models = list.data.map { item in
      let name = item.id.hasPrefix("/") ? URL(filePath: item.id).lastPathComponent : item.id
      return LocalModelServer.Model(name, state: .loaded)
    }
    return LocalModelServer(provider: .llamaCpp, models: models)
  }
}

private struct OllamaModels: Decodable {
  struct Item: Decodable {
    let name: String
    let size: UInt64?
    let size_vram: UInt64?
    let expires_at: String?
  }

  let models: [Item]
}

private struct CompatibleModels: Decodable {
  struct Item: Decodable { let id: String }
  let object: String
  let data: [Item]
}

private struct StudioModels: Decodable {
  struct Model: Decodable {
    let key: String
    let size_bytes: UInt64
    let loaded_instances: [Instance]
  }

  struct Instance: Decodable { let id: String }
  let models: [Model]
}
