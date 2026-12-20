import SwiftUI
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)), .serialized)
struct SessionResourceSnapshotTests {
  @Test(arguments: TamokSnapshot.Appearance.allCases, TamokSnapshot.typeSizes)
  func figures(appearance: TamokSnapshot.Appearance, size: DynamicTypeSize) {
    let store = HostStore()
    store.apply(.sessionResources(SessionResources(asOf: .now, sessions: [
      "busy": SessionResourceUsage(cpuPercent: 234, memoryBytes: 512 << 20, processes: 9, unreadable: 0),
      "first": SessionResourceUsage(cpuPercent: nil, memoryBytes: 1536 << 20, processes: 3, unreadable: 1),
    ])))
    let scene = VStack(spacing: 12) {
      ForEach(["busy", "first", "missing"], id: \.self) { id in
        SessionResourceLine(entry: store.resources.entry(for: id))
      }
    }
    .environment(\.locale, Locale(identifier: "en_US"))
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Palette.page)
    TamokSnapshot.assert(
      scene, named: "\(appearance.rawValue)-\(TamokSnapshot.name(size))", appearance: appearance, size: size,
      width: 320, height: size.isAccessibilitySize ? 248 : 100
    )
  }
}
