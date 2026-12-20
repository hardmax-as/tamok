/// Counts open, authenticated WebSocket clients.
public actor LiveClients {
  public private(set) var count = 0
  public init() {}
  func opened() {
    count += 1
  }

  func closed() {
    count = max(0, count - 1)
  }
}
