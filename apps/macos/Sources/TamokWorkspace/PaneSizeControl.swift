import SwiftUI
import TamokClient
import TamokProtocol

struct PaneSizeControl: View {
  let connection: HostConnection
  let session: String
  let pane: UUID
  let epoch: UUID?
  let selected: Bool
  @State private var owner: SizeOwner?
  @State private var working = false
  @State private var lifetime = UUID()
  @State private var message: String?
  @State private var columns = "80"
  @State private var rows = "24"

  var body: some View {
    VStack {
      if let owner {
        HStack {
          TextField("Columns", text: $columns).frame(width: 42).accessibilityLabel("Columns")
          Text("×")
          TextField("Rows", text: $rows).frame(width: 36).accessibilityLabel("Rows")
          Button("Apply Size") {
            guard let cols = Int(columns), let height = Int(rows),
                  (1 ... 160).contains(cols), (1 ... 64).contains(height)
            else {
              message = "Choose 1–160 columns and 1–64 rows."
              return
            }
            perform(.resize(columns: cols, rows: height), owner: owner)
          }
          Button("Release") { perform(.release, owner: owner) }.accessibilityLabel("Release Size Control")
        }
      } else if let epoch {
        Button("Take Size Control") {
          working = true
          let current = lifetime
          Task {
            let candidate = await connection.nextSizeOwner(epoch: epoch, pane: pane)
            guard current == lifetime else { working = false; return }
            await apply(.take, owner: candidate, lifetime: current)
          }
        }
      }
      if let message {
        Text(verbatim: message).font(.caption)
      } else if selected, epoch == nil {
        Text("Size control requires a Mac authorized by this host.").font(.caption)
      }
    }
    .disabled(working || !selected)
    .onDisappear {
      lifetime = UUID()
      if let owner {
        self.owner = nil
        Task { try? await connection.sizeControl(.release, owner: owner, sessionId: session) }
      }
    }
    .onChange(of: epoch) {
      lifetime = UUID()
      guard owner != nil else { return }
      owner = nil
      message = "Size control expired. Take control again."
    }
  }

  private func perform(_ action: SizeAction, owner: SizeOwner) {
    working = true
    let current = lifetime
    Task { await apply(action, owner: owner, lifetime: current) }
  }

  private func apply(_ action: SizeAction, owner candidate: SizeOwner, lifetime current: UUID) async {
    defer { working = false }
    do {
      try await connection.sizeControl(action, owner: candidate, sessionId: session)
      message = nil
      switch action {
      case .take:
        if current == lifetime {
          owner = candidate
        } else {
          try? await connection.sizeControl(.release, owner: candidate, sessionId: session)
        }
      case .release: owner = nil
      case .resize: break
      }
    } catch {
      if case let .server(reason) = error {
        message = String(VTSanitizer.plainText(reason.message).prefix(300))
        if reason.code == .stalePrompt || reason.code == .unauthorized {
          owner = nil
        }
      } else {
        message = error.message
        owner = nil
        // A lost receipt may follow a successful claim. Relinquish only that exact grant.
        try? await connection.sizeControl(.release, owner: candidate, sessionId: session)
      }
    }
  }
}
