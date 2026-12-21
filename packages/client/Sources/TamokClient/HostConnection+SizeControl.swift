import Foundation
import TamokProtocol

/// Which client decides a terminal's size. Only ever called from a user's tap.
public extension HostConnection {
  func nextSizeOwner(epoch: UUID, pane: UUID) -> SizeOwner {
    sizeClaim += 1
    return SizeOwner(epoch: epoch, pane: pane, claim: sizeClaim)
  }

  func sizeControl(_ action: SizeAction, owner: SizeOwner, sessionId: String) async throws(ConnectionError) {
    guard wantsSizeControl, sizeEpoch == owner.epoch else {
      throw .server(WireError(code: .stalePrompt, message: "Size control expired. Take control again."))
    }
    sizeRequestNumber += 1
    let id = String(sizeRequestNumber)
    try await write(
      .sizeControl(requestId: id, sessionId: sessionId, owner: owner, action: action),
      id: id,
      pending: nil
    )
  }
}
