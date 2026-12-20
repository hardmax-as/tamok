#if canImport(Darwin)
  import Dispatch

  public extension DeviceStore {
    /// The store lock can wait for another process's Keychain I/O. That wait, the Keychain calls and the file I/O run
    /// on this store's own serial queue, not on the cooperative pool, where they would also hold up the hooks that ask
    /// whether a phone can answer (TAM-159).
    nonisolated var unownedExecutor: UnownedSerialExecutor {
      queue.asUnownedSerialExecutor()
    }
  }
#endif
