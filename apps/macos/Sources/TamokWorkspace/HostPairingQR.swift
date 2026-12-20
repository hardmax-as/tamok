import CoreImage
import Foundation
import TamokProtocol

/// Parsed output of `tamok-host pair --url <url>` ready to display as a scannable QR code in Workspace.
nonisolated struct HostPairingQRPayload: Equatable, Sendable {
  let formattedCode: String
  let rawCode: String
  let hostURL: String
  let expiresNote: String?
  let link: PairingLink

  /// Parses the stdout lines printed by `tamok-host pair`. Never logs or executes anything from stdout.
  static func parse(_ output: String) -> HostPairingQRPayload? {
    var formattedCode: String?
    var expiresNote: String?
    var hostURL: String?

    for rawLine in output.split(whereSeparator: \.isNewline) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("Pairing code:") {
        let rest = line.dropFirst("Pairing code:".count).trimmingCharacters(in: .whitespaces)
        let parts = rest.split(separator: "(", maxSplits: 1)
        let candidate = parts[0].trimmingCharacters(in: .whitespaces)
        if !candidate.isEmpty, candidate.count <= 32 {
          formattedCode = candidate
        }
        if parts.count == 2 {
          let note = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " )"))
          if !note.isEmpty, note.count <= 120 {
            expiresNote = note
          }
        }
      } else if line.hasPrefix("Host URL:") {
        let rest = line.dropFirst("Host URL:".count).trimmingCharacters(in: .whitespaces)
        let urlToken = rest.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        if urlToken.hasPrefix("https://"), urlToken.count <= 256, URL(string: urlToken) != nil {
          hostURL = urlToken
        }
      }
    }

    guard let formattedCode, let hostURL else { return nil }
    let rawCode = formattedCode.replacingOccurrences(of: "-", with: "")
    guard rawCode.count >= 6, rawCode.count <= 64,
          rawCode.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) })
    else { return nil }

    let link = PairingLink(host: hostURL, code: rawCode)
    guard link.string.count <= PairingLink.maxLength else { return nil }
    return HostPairingQRPayload(
      formattedCode: formattedCode,
      rawCode: rawCode,
      hostURL: hostURL,
      expiresNote: expiresNote,
      link: link
    )
  }
}

/// Renders a high-contrast, crisp QR code `CGImage` for a `PairingLink` without interpolation blur.
nonisolated enum HostPairingQRRenderer {
  private static let context = CIContext(options: [.useSoftwareRenderer: false])

  static func render(_ payload: String, dimension: CGFloat = 200) -> CGImage? {
    guard !payload.isEmpty, payload.utf8.count <= PairingLink.maxLength,
          let filter = CIFilter(name: "CIQRCodeGenerator")
    else { return nil }
    filter.setValue(Data(payload.utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    guard let output = filter.outputImage else { return nil }
    let extent = output.extent.integral
    guard extent.width > 0, extent.height > 0 else { return nil }
    let scale = max(1, floor(dimension / max(extent.width, extent.height)))
    let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    return context.createCGImage(scaled, from: scaled.extent)
  }
}

/// Runs explicit user-triggered `tamok-host` pairing and Tailscale Serve commands in Workspace.
nonisolated enum HostPairingRunner {
  enum PairOutcome: Equatable, Sendable {
    case paired(HostPairingQRPayload)
    case failed(String)
  }

  enum PublishOutcome: Equatable, Sendable {
    case published
    case failed(String)
  }

  private static func scopedEnvironment(dataDirectory: URL, tailscale: String?) -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    env["TAMOK_DATA_DIR"] = dataDirectory.path
    if let tailscale, !tailscale.isEmpty {
      env["TAMOK_TAILSCALE_CLI"] = tailscale
    }
    return env
  }

  /// Mints a one-time pairing code for an already verified Serve route, strictly on explicit user tap.
  @concurrent static func createPairingCode(
    helper: URL,
    dataDirectory: URL,
    routeURL: String,
    tailscale: String?
  ) async -> PairOutcome {
    let env = scopedEnvironment(dataDirectory: dataDirectory, tailscale: tailscale)
    guard let data = LocalCommand.read(
      helper.path,
      ["pair", "--url", routeURL],
      environment: env,
      timeout: .seconds(10)
    ) else {
      return .failed("Could not create a pairing code. Check that the local host and Tailscale are running.")
    }
    guard let text = String(bytes: data, encoding: .utf8),
          let payload = HostPairingQRPayload.parse(text)
    else {
      return .failed("The local host did not return an HTTPS pairing link. Refresh iPhone setup and try again.")
    }
    return .paired(payload)
  }

  /// Publishes the verified local host port via `tamok-host serve-route publish`, strictly on explicit user tap.
  @concurrent static func publishRoute(
    helper: URL,
    dataDirectory: URL,
    tailscale: String?
  ) async -> PublishOutcome {
    let env = scopedEnvironment(dataDirectory: dataDirectory, tailscale: tailscale)
    guard LocalCommand.read(
      helper.path,
      ["serve-route", "publish"],
      environment: env,
      timeout: .seconds(15)
    ) != nil else {
      return .failed("Could not publish the Tailscale Serve route. Open Tailscale or run the Terminal command below.")
    }
    return .published
  }
}
