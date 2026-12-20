// Helper for check-update (TAM-153): a throwaway Ed25519 key and archive signatures in Sparkle's encoding, and
// accessibility reads and presses on the one Workspace process the check launched.
//
//   keygen                      prints "<seed base64> <public key base64>"
//   sign <seed base64> <file>   prints the base64 signature of the file's bytes
//   press-menu <pid> <title>    presses the menu item with that title in the process's menu bar
//   press <pid> <title>         presses the first button with that title in the process's windows
//   texts <pid>                 prints the static texts and [button titles] in the process's windows
//   window <pid> <title part>   prints the window number of the process's window whose title contains the part
import AppKit
import ApplicationServices
import CryptoKit
import Foundation

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
  var value: CFTypeRef?
  return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func string(_ element: AXUIElement, _ name: String) -> String {
  attribute(element, name) as? String ?? ""
}

func descendants(_ root: AXUIElement, limit: Int = 6000) -> [AXUIElement] {
  var found: [AXUIElement] = []
  var stack = [root]
  while let element = stack.popLast(), found.count < limit {
    found.append(element)
    stack += attribute(element, "AXChildren") as? [AXUIElement] ?? []
  }
  return found
}

func press(_ element: AXUIElement?) -> Bool {
  guard let element else { return false }
  return AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
}

let arguments = CommandLine.arguments
func application() -> AXUIElement {
  AXUIElementCreateApplication(pid_t(arguments[2]) ?? 0)
}

func windows() -> [AXUIElement] {
  attribute(application(), "AXWindows") as? [AXUIElement] ?? []
}

switch arguments.count > 1 ? arguments[1] : "" {
case "keygen":
  let key = Curve25519.Signing.PrivateKey()
  print(key.rawRepresentation.base64EncodedString(), key.publicKey.rawRepresentation.base64EncodedString())
case "sign" where arguments.count == 4:
  let seed = Data(base64Encoded: arguments[2]) ?? Data()
  let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
  let archive = try Data(contentsOf: URL(filePath: arguments[3]))
  let signature = try key.signature(for: archive)
  print(signature.base64EncodedString())
case "press-menu" where arguments.count == 4:
  let bar = attribute(application(), "AXMenuBar").map { $0 as! AXUIElement } // swiftlint:disable:this force_cast
  let item = bar.flatMap { menu in
    descendants(menu).first { string($0, "AXRole") == "AXMenuItem" && string($0, "AXTitle") == arguments[3] }
  }
  exit(press(item) ? 0 : 1)
case "press" where arguments.count == 4:
  let button = windows().lazy.flatMap { descendants($0) }
    .first { string($0, "AXRole") == "AXButton" && string($0, "AXTitle") == arguments[3] }
  exit(press(button) ? 0 : 1)
case "texts" where arguments.count == 3:
  for element in windows().flatMap({ descendants($0) }) {
    switch string(element, "AXRole") {
    case "AXStaticText": print(string(element, "AXValue").replacingOccurrences(of: "\n", with: " "))
    case "AXButton" where !string(element, "AXTitle").isEmpty: print("[\(string(element, "AXTitle"))]")
    default: break
    }
  }
case "window" where arguments.count == 4:
  let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
  let match = list.first {
    ($0[kCGWindowOwnerPID as String] as? Int32) == pid_t(arguments[2])
      && (($0[kCGWindowName as String] as? String) ?? "").contains(arguments[3])
  }
  guard let number = match?[kCGWindowNumber as String] as? Int else { exit(1) }
  print(number)
default:
  FileHandle.standardError.write(Data("unknown command\n".utf8))
  exit(2)
}
