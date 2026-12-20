import TamokProtocol

/// One ordered request stream per authenticated connection. Eviction never makes an old number new.
struct SizeReceipts {
  struct Operation: Equatable {
    let session: String
    let owner: SizeOwner
    let action: SizeAction

    var kind: AuditEntry.Kind {
      switch action {
      case .take: .takeSize
      case .resize: .resize
      case .release: .releaseSize
      }
    }
  }

  enum Admission {
    case perform(UInt64)
    case replay(WireError?)
  }

  private struct Receipt {
    let number: UInt64
    let operation: Operation
    let error: WireError?
  }

  private var last: UInt64?
  private var slots = [Receipt?](repeating: nil, count: 64)

  func admit(_ request: String, operation: Operation, active: SizeOwner?) throws -> Admission {
    guard request.utf8.count <= 20, let number = UInt64(request), String(number) == request,
          operation.session.utf8.count <= 256 else { throw SizeControlError.refused }
    guard let last, number <= last else { return .perform(number) }
    guard let receipt = slots[index(number)], receipt.number == number, receipt.operation == operation else {
      throw SizeControlError.expired
    }
    if receipt.error == nil {
      // An old successful take cannot tell a client it still owns a released or replaced grant.
      if operation.action == .release {
        guard active == nil else { throw SizeControlError.expired }
      } else {
        guard active == operation.owner else { throw SizeControlError.expired }
      }
    }
    return .replay(receipt.error)
  }

  mutating func record(_ number: UInt64, operation: Operation, error: WireError?) {
    last = number
    slots[index(number)] = Receipt(number: number, operation: operation, error: error)
  }

  private func index(_ number: UInt64) -> Int {
    Int(number % UInt64(slots.count))
  }
}
