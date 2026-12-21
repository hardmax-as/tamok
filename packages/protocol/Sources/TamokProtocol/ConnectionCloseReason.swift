/// Fixed close reasons for the main `/v1` WebSocket that a client acts on.
public enum ConnectionCloseReason {
  /// The host no longer accepts this device: it was unpaired while connected. Sent with close code 1008.
  public static let unpaired = "device unpaired"
}
