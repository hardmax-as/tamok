#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// One host's inbox layout. Registration, disk replacement and publication are serialized so a reconnect
/// cannot miss a write between reading its initial snapshot and subscribing for the next one.
public actor InboxGroupStore {
  #if canImport(Darwin)
    private let queue = DispatchSerialQueue(label: "tamok.groups", qos: .utility)
    public nonisolated var unownedExecutor: UnownedSerialExecutor {
      queue.asUnownedSerialExecutor()
    }
  #endif

  private let file: URL
  private var cached: InboxGroups?
  private var clients: [UUID: Outbox] = [:]

  init(directory: URL) {
    file = directory.appending(path: "groups.json")
  }

  func connect(_ id: UUID, outbox: Outbox) {
    clients[id] = outbox
    do {
      try list(to: outbox)
    } catch {
      outbox.yield(.error(Self.storageError))
    }
  }

  func disconnect(_ id: UUID) {
    clients.removeValue(forKey: id)
  }

  func list(to outbox: Outbox) throws {
    try outbox.yield(.groups(snapshot()))
  }

  func snapshot() throws -> InboxGroups {
    if let cached {
      return cached
    }
    var info = stat()
    let state: InboxGroups
    if lstat(file.path, &info) == 0 {
      guard info.st_mode & S_IFMT == S_IFREG,
            let data = BoundedFile.whole(file.path, maxBytes: WireLimits.maxFrameBytes),
            let decoded = try? WireCoding.decoder().decode(InboxGroups.self, from: data)
      else { throw Self.storageError }
      do { try decoded.validate() } catch { throw Self.storageError }
      state = decoded
    } else {
      guard errno == ENOENT else { throw Self.storageError }
      state = InboxGroups()
    }
    cached = state
    return state
  }

  func update(_ change: @Sendable (inout InboxGroups) throws -> Void) throws {
    let previous = try snapshot()
    var next = previous
    try change(&next)
    try next.validate()
    guard next != previous else { return }
    do {
      try SecureFile.write(WireCoding.wireEncoder().encode(next), to: file)
    } catch {
      throw Self.storageError
    }
    cached = next
    for outbox in clients.values {
      outbox.yield(.groups(next))
    }
  }

  private static let storageError = WireError(
    code: .adapterFailed,
    message: "The host could not access its inbox groups"
  )
}

extension InboxGroups {
  func index(of id: UUID) throws -> Int {
    guard let index = groups.firstIndex(where: { $0.id == id }) else {
      throw WireError(code: .refused, message: "This group no longer exists")
    }
    return index
  }

  mutating func delete(_ id: UUID) throws {
    let index = try index(of: id)
    groups.remove(at: index)
    folders = folders.filter { $0.value != id }
    pinnedSessions = pinnedSessions.filter { $0.value != id }
  }

  mutating func reorder(_ ids: [UUID], previous: [UUID]) throws {
    if previous != groups.map(\.id) {
      throw WireError(code: .refused, message: "The group order changed on another device. Try the move again.")
    }
    guard ids.count == groups.count, Set(ids) == Set(groups.map(\.id)) else {
      throw WireError(code: .refused, message: "Reorder must include every current group exactly once")
    }
    groups = try ids.map { try groups[index(of: $0)] }
  }

  mutating func move(_ member: InboxGroupMember, to target: UUID?) throws {
    if let target {
      _ = try index(of: target)
    }
    switch member {
    case let .folder(id):
      try Self.validateMember(id)
      folders[id] = target
    case let .pinnedSession(id):
      try Self.validateMember(id)
      pinnedSessions[id] = target
    }
  }

  fileprivate func validate() throws {
    guard groups.count <= Self.maxGroups, folders.count + pinnedSessions.count <= Self.maxMembers else {
      throw WireError(code: .tooLarge, message: "Too many inbox groups or members")
    }
    let ids = Set(groups.map(\.id))
    guard ids.count == groups.count, folders.values.allSatisfy(ids.contains),
          pinnedSessions.values.allSatisfy(ids.contains)
    else {
      throw WireError(code: .refused, message: "Invalid group assignment or duplicate group ID")
    }
    for group in groups {
      guard group.name.count <= Self.maxNameCharacters, group.name.utf8.count <= 320 else {
        throw WireError(code: .tooLarge, message: "The group name is too long")
      }
      guard !group.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            group.name.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil
      else {
        throw WireError(code: .refused, message: "A group needs a single-line name")
      }
    }
    try folders.keys.forEach(Self.validateMember)
    try pinnedSessions.keys.forEach(Self.validateMember)
    guard try WireCoding.wireEncoder().encode(ServerFrame.groups(self)).count <= WireLimits.maxFrameBytes else {
      throw WireError(code: .tooLarge, message: "The group layout exceeds the frame limit")
    }
  }

  private static func validateMember(_ id: String) throws {
    guard !id.isEmpty, id.utf8.count <= 4096 else {
      throw WireError(code: .refused, message: "Invalid group member ID")
    }
  }
}
