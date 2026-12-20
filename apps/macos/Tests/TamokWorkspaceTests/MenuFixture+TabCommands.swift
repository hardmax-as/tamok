import AppKit
@testable import TamokWorkspace

extension MenuFixture {
  /// Open In requests as "<app id> <folder>", and the links Open Pull Request opened (TAM-122).
  var openedIn: [String] {
    requests.openedIn
  }

  var openedURLs: [URL] {
    requests.openedURLs
  }

  /// The title of the first item that starts with `prefix`, such as "Open in …", whose app depends on the Mac.
  func title(startingWith prefix: String) -> String? {
    let menu = openMenu()
    menu.update()
    return menu.items.first { $0.title.hasPrefix(prefix) }?.title
  }
}
