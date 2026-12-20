import SwiftUI

struct AddHostView: View {
  let workspace: Workspace
  @Environment(\.dismiss) private var dismiss
  @State private var address = ""
  @State private var code = ""
  @State private var remember = false
  @State private var pairing = false
  @State private var errorMessage: String?

  private var pairingHint: String {
    if remember {
      return "Save this pairing in Keychain to reopen its readers after quitting."
    }
    if workspace.canRemember {
      return "Pair for this launch. Pairing again with this option off removes the saved pairing for this address."
    }
    return "Pair for this launch. Remembering hosts is unavailable."
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Add Remote Mac").font(.title2)
      Form {
        TextField("Host address", text: $address, prompt: Text("https://mac.tailnet.ts.net"))
          .accessibilityIdentifier("pair.address")
        SecureField("Pairing code", text: $code)
          .accessibilityIdentifier("pair.code")
        Toggle("Remember this host", isOn: $remember).disabled(!workspace.canRemember)
          .accessibilityIdentifier("pair.remember")
      }
      .disabled(pairing)
      Text(pairingHint)
        .foregroundStyle(.secondary)
      if let errorMessage {
        Text(errorMessage).foregroundStyle(.red)
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(pairing)
        Button(pairing ? "Pairing…" : "Pair") {
          pairing = true
          Task { await pair() }
        }
        .accessibilityIdentifier("pair.submit")
        .keyboardShortcut(.defaultAction)
        .disabled(pairing || address.isEmpty || code.isEmpty)
      }
    }
    .padding(24)
    .frame(width: 430)
    .interactiveDismissDisabled(pairing)
  }

  private func pair() async {
    errorMessage = nil
    defer { pairing = false }
    do {
      let outcome = try await workspace.pair(address: address, code: code, remember: remember)
      code = ""
      switch outcome {
      case .connected: dismiss()
      case .storageFailure:
        errorMessage = "Could not update the saved pairing. Check Keychain access and pair again with a fresh code."
      }
    } catch {
      errorMessage = error.message
    }
  }
}
