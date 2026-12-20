#if canImport(SwiftTerm)
  import Foundation
  import SwiftTerm

  /// A viewer never answers, opens links or touches the clipboard.
  extension TerminalScreenContainer: TerminalViewDelegate {
    func sizeChanged(source _: TerminalView, newCols _: Int, newRows _: Int) {}
    func setTerminalTitle(source _: TerminalView, title _: String) {}
    func hostCurrentDirectoryUpdate(source _: TerminalView, directory _: String?) {}
    func send(source _: TerminalView, data _: ArraySlice<UInt8>) {}
    func scrolled(source _: TerminalView, position _: Double) {}
    func requestOpenLink(source _: TerminalView, request _: TerminalLinkRequest) {}
    func requestOpenLink(source _: TerminalView, link _: String, params _: [String: String]) {}
    func bell(source _: TerminalView) {}
    func clipboardCopy(source _: TerminalView, content _: Data) {}
    func clipboardRead(source _: TerminalView) -> Data? {
      nil
    }

    func iTermContent(source _: TerminalView, content _: ArraySlice<UInt8>) {}
    func rangeChanged(source _: TerminalView, startY: Int, endY: Int) {
      #if DEBUG
        if startY <= 0, endY >= 0 {
          experiment?.preparedFirstRow()
        }
      #endif
    }
  }
#endif
