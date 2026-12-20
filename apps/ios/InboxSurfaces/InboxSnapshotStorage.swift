import Foundation

nonisolated struct InboxSnapshotStorage {
  let file: URL?
  let defaults: UserDefaults?

  static var shared: Self {
    Self(
      file: FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: InboxSnapshot.group)?
        .appending(path: "inbox-v2.json"),
      defaults: UserDefaults(suiteName: InboxSnapshot.group)
    )
  }

  /// The previous defaults blob could contain session titles and endpoint addresses. Never decode or migrate it.
  @discardableResult
  func discardLegacy() -> Bool {
    guard defaults?.object(forKey: "inboxSnapshot") != nil else { return false }
    defaults?.removeObject(forKey: "inboxSnapshot")
    return true
  }

  func read() -> InboxSnapshot {
    guard let file, let data = try? Data(contentsOf: file),
          let snapshot = try? JSONDecoder().decode(InboxSnapshot.self, from: data) else { return InboxSnapshot() }
    return snapshot
  }

  func save(_ snapshot: InboxSnapshot) -> Bool {
    guard let file else { return false }
    do {
      try JSONEncoder().encode(snapshot).write(
        to: file,
        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
      )
      return true
    } catch { return false }
  }
}
