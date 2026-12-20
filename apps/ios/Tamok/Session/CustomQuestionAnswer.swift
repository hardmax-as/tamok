import SwiftUI
import TamokProtocol

struct CustomQuestionAnswer: View {
  let permission: PermissionRequest
  @Binding var draft: String
  let canSend: Bool
  let send: (String) -> Void
  @State private var editing = false
  @FocusState private var focused: Bool

  var body: some View {
    if editing {
      VStack(alignment: .leading) {
        TextField("Your answer", text: $draft)
          .textFieldStyle(.roundedBorder)
          .focused($focused)
          .submitLabel(.done)
          .onSubmit { focused = false }
          .accessibilityIdentifier("question-custom-field")
          .onAppear { focused = true }
          .onDisappear { focused = false }
        HStack {
          Button("Done") { focused = false }
            .accessibilityIdentifier("question-keyboard-done")
          Spacer()
          Button("Send answer") {
            focused = false
            send(draft)
          }
          .buttonStyle(.pill)
          .disabled(!canSend || !permission.permits(.customAnswer(draft)))
          .accessibilityIdentifier("question-custom-send")
        }
      }
    } else {
      Button("Type something…") { editing = true }
        .buttonStyle(.pill(.secondary))
        .accessibilityIdentifier("question-custom-open")
    }
  }
}
