import Foundation
import TamokClient
import TamokProtocol
import UIKit

/// Pairing, renaming and removing machines (TAM-55), and their push preview keys.
extension AppModel {
  // MARK: - Pairing

  /// Pairs a machine. A new address adds a machine; an address that is already paired replaces that pairing
  /// (same id, so its pins and name stay).
  func pair(hostInput: String, code: String) async {
    pairingError = nil
    let endpoint: HostEndpoint
    do {
      endpoint = try HostEndpoint(userInput: hostInput)
    } catch {
      pairingError = PairingError.invalidHostURL.message
      return
    }
    setPairing(true)
    defer { setPairing(false) }
    do {
      let reply = try await pairing.pair(endpoint: endpoint, code: code, deviceName: UIDevice.current.name)
      addPairing(endpoint: endpoint, reply: reply)
    } catch {
      pairingError = error.message
    }
  }

  /// Stores a pairing reply as a machine and connects to it.
  func addPairing(endpoint: HostEndpoint, reply: PairResponse, now: Date = Date()) {
    let existing = records.first { $0.endpoint == endpoint }
    let record = HostRecord(
      id: existing?.id ?? HostRecord.newID(),
      endpoint: endpoint,
      deviceId: reply.deviceId,
      token: reply.token,
      hostName: reply.hostName,
      displayName: existing?.displayName,
      pushKeyId: reply.pushKey?.id ?? existing?.pushKeyId,
      pairedAt: existing?.pairedAt ?? now
    )
    do {
      try hostStore.save(record)
    } catch {
      pairingError = "Paired, but the device token could not be saved in the Keychain. Try again."
      return
    }
    savePushKey(reply.pushKey)
    if let old = existing?.pushKeyId, old != record.pushKeyId {
      deleteKeyIfUnused(old, except: record.id)
    }
    setRecords(HostRecord.ordered(records.filter { $0.id != record.id } + [record]))
    defaults.set(false, forKey: Self.demoDefaultsKey)
    setOnboardingHost(record.id)
    if isDemo {
      setDemo(false)
      connectAll()
    } else {
      host(id: record.id)?.stop()
      let link = makeLink(record)
      setHosts(HostRecord.ordered(records).compactMap { candidate in
        candidate.id == record.id ? link : host(id: candidate.id)
      })
      link.start()
      setPhase(.connected)
      hostsChanged()
    }
  }

  /// Keeps a push preview key from the pairing reply. A host that predates TAM-30 sends none; one that
  /// fails to save is sent again after the next `registerPushToken`.
  func savePushKey(_ key: PushPreviewKey?) {
    if let key {
      try? pushKeys?.save(key)
    }
  }

  /// A machine sent its preview key (after every push token registration): remember which key is whose, so
  /// push routing and removing the machine find it.
  func didReceivePushKey(_ key: PushPreviewKey, hostId: String) {
    guard var record = records.first(where: { $0.id == hostId }), record.pushKeyId != key.id else { return }
    let old = record.pushKeyId
    record.pushKeyId = key.id
    store(record)
    if let old {
      deleteKeyIfUnused(old, except: hostId)
    }
  }

  /// A machine said how it pushes (TAM-147, on every connect and token change): through the relay, this phone
  /// registers there and gives the machine only a handle and send key; directly, it deletes any relay registration it
  /// kept for that machine. The registration stays in the machine's Keychain record.
  func resolvePushRoute(
    hostId: String, route: PushRoute, token: String, environment: PushEnvironment
  ) async -> PushRelayRegistration? {
    guard let stored = records.first(where: { $0.id == hostId }) else { return nil }
    let resolution = await relayRegistrar.resolve(
      route: route, token: token, environment: environment, stored: stored.pushRelay
    )
    if resolution.changed, var record = records.first(where: { $0.id == hostId }) {
      record.pushRelay = resolution.stored
      store(record)
    }
    return resolution.forHost
  }

  // MARK: - Rename and remove

  /// Settings → Rename: the name this phone shows for the machine. Empty goes back to the machine's own name.
  func rename(hostId: String, to name: String) {
    guard var record = records.first(where: { $0.id == hostId }) else { return }
    record.displayName = HostRecord.cleanedDisplayName(name, hostName: record.hostName)
    store(record)
  }

  /// Settings → Remove: asks the machine to revoke this phone's token when it can be reached (best effort, a few
  /// seconds at most), then forgets the machine, its token and its preview key on the phone.
  func remove(hostId: String) async {
    if let host = host(id: hostId), let record = host.record, host.store.connection.isLive {
      let client = host.client
      _ = await withTaskGroup(of: Bool.self) { group in
        group.addTask { await (try? client.revokeDevice(record.deviceId)) != nil }
        group.addTask {
          try? await Task.sleep(for: .seconds(4))
          return false
        }
        let first = await group.next() ?? false
        group.cancelAll()
        return first
      }
    }
    forget(hostId: hostId)
  }

  /// Forgets one machine on the phone. With none left the onboarding comes back.
  func forget(hostId: String) {
    SessionDetailModel.forgetDrafts(hostId: hostId)
    let record = records.first { $0.id == hostId }
    unregisterFromRelay(record)
    try? hostStore.delete(id: hostId)
    if let key = record?.pushKeyId {
      deleteKeyIfUnused(key, except: hostId)
    }
    setRecords(records.filter { $0.id != hostId })
    if let host = host(id: hostId) {
      host.stop()
      setHosts(hosts.filter { $0.id != hostId })
      hostsChanged()
    }
    if !isPaired, !isDemo {
      showOnboardingAgain(true)
    }
  }

  /// Forgets every machine: the E2E launch path (`showOnboarding: false`, it pairs again at once) and tests.
  func unpair(showOnboarding: Bool = true) {
    for record in records {
      SessionDetailModel.forgetDrafts(hostId: record.id)
      unregisterFromRelay(record)
      try? hostStore.delete(id: record.id)
    }
    try? legacyStore.delete()
    try? pushKeys?.deleteAll()
    setRecords([])
    setDemo(false)
    defaults.set(false, forKey: Self.demoDefaultsKey)
    stopAll()
    showOnboardingAgain(showOnboarding)
  }

  /// A machine that no longer accepts this phone: forget it and pair it again.
  func pairAgain(hostId: String) {
    forget(hostId: hostId)
    if isPaired {
      pairAnotherMachine()
    }
  }

  // MARK: - Helpers

  private func store(_ record: HostRecord) {
    try? hostStore.save(record)
    setRecords(records.map { $0.id == record.id ? record : $0 })
    host(id: record.id)?.update(record)
  }

  /// Deletes a forgotten machine's relay registration at the relay (best effort, in the background), so the
  /// machine's handle stops working there too.
  private func unregisterFromRelay(_ record: HostRecord?) {
    guard let registration = record?.pushRelay else { return }
    let registrar = relayRegistrar
    Task { await registrar.unregister(registration) }
  }

  private func deleteKeyIfUnused(_ keyId: String, except hostId: String) {
    guard !records.contains(where: { $0.id != hostId && $0.pushKeyId == keyId }) else { return }
    try? pushKeys?.delete(id: keyId)
  }
}
