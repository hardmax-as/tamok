import SwiftUI
import TamokClient

extension View {
  func inboxSessionSearchSheet(
    isPresented: Binding<Bool>,
    hosts: [HostLink],
    initialQuery: String,
    open: @escaping (HostSessionKey) -> Void
  ) -> some View {
    sheet(isPresented: isPresented) {
      SessionSearchView(hosts: hosts.map(\.sessionSearchHost), initialQuery: initialQuery, open: open)
        .font(.hanken(.body))
        .foregroundStyle(Palette.ink)
        .presentationBackground(Palette.page)
    }
  }
}
