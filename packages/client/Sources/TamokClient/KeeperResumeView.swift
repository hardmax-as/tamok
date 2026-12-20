import SwiftUI
import TamokProtocol

public struct KeeperResumeView: View {
  let offer: KeeperResumeOffer
  let folder: String
  let scrollsCommand: Bool
  let run: () async throws -> Void
  @State private var waiting = false
  @State private var failed = false

  public init(
    offer: KeeperResumeOffer,
    folder: String,
    scrollsCommand: Bool = true,
    run: @escaping () async throws -> Void
  ) {
    self.offer = offer
    self.folder = folder
    self.scrollsCommand = scrollsCommand
    self.run = run
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Resume conversation").font(.headline)
      Text(verbatim: folder.debugDescription)
      let command = Text(verbatim: offer.command).font(.body.monospaced()).textSelection(.enabled)
      if scrollsCommand {
        ScrollView { command }
      } else {
        command.fixedSize(horizontal: false, vertical: true)
      }
      Button("Resume in New Terminal") {
        waiting = true
        Task {
          defer { waiting = false }
          do { try await run() } catch { failed = true }
        }
      }.disabled(waiting)
      if failed {
        Text("The host could not confirm the resume. Check the session list.")
      }
    }.padding()
  }
}
