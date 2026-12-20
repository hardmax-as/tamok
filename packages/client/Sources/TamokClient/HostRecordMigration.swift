import Foundation
import TamokProtocol

/// Moves the single pairing from before TAM-55 (`KeychainCredentialStore`, account "default") into a
/// `HostRecord`, so an upgraded app keeps working without asking the user to pair again.
///
/// - Runs at launch. With no records and a legacy pairing, the legacy pairing becomes the first record: same
///   address, device id, token and host name, a fresh `id`, and the push preview key already in the Keychain
///   (when exactly one is stored; otherwise the host sends it again on the next connect).
/// - The legacy item is deleted only after the record is saved, so a failed save is retried on the next launch.
/// - When records exist and the legacy item names one of them (a migration that stopped before the delete), the
///   leftover is deleted. Anything else is left alone: the app never deletes a secret it cannot account for.
public nonisolated enum HostRecordMigration {
  public struct Outcome: Equatable, Sendable {
    public var records: [HostRecord]
    /// The record made from the legacy pairing on this run, if any (the app moves its pins under it).
    public var migratedHostId: String?
  }

  @MainActor
  public static func run(
    legacy: any CredentialStoring,
    records store: any HostRecordStoring,
    pushKeys: (any PushPreviewKeyStoring)?,
    now: Date = Date(),
    newID: () -> String = HostRecord.newID
  ) -> Outcome {
    let existing = (try? store.loadAll()) ?? []
    let old: HostCredentials? = (try? legacy.load()) ?? nil
    guard let old else {
      return Outcome(records: existing, migratedHostId: nil)
    }
    if !existing.isEmpty {
      if existing.contains(where: { $0.endpoint == old.endpoint && $0.deviceId == old.deviceId }) {
        try? legacy.delete()
      }
      return Outcome(records: existing, migratedHostId: nil)
    }
    let keys = (pushKeys?.keyIDs() ?? []).filter { $0 != PushPreviewKey.simulatorTest.id }
    let record = HostRecord(
      id: newID(),
      endpoint: old.endpoint,
      deviceId: old.deviceId,
      token: old.token,
      hostName: old.hostName,
      pushKeyId: keys.count == 1 ? keys.first : nil,
      pairedAt: now
    )
    do {
      try store.save(record)
    } catch {
      // Use it for this launch; the legacy item (and the pins) stay as they are, so the next launch tries again.
      return Outcome(records: [record], migratedHostId: nil)
    }
    try? legacy.delete()
    return Outcome(records: [record], migratedHostId: record.id)
  }
}
