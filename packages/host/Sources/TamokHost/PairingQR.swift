#if canImport(CoreImage)
  import CoreImage
#endif
#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// The QR code `tamok-host pair` prints (TAM-50): a `PairingLink` (`tamok://pair?host=…&code=…`) the phone's
/// camera scans instead of typing both. Drawn with CoreImage's built-in generator (a system framework, no
/// dependency) as half-block characters, black on white whatever the terminal's colours, with a quiet zone.
public enum PairingQR {
  /// The modules of the QR code for `text`, row by row (true = dark). Nil when CoreImage cannot make one.
  public static func matrix(_ text: String) -> [[Bool]]? {
    #if canImport(CoreImage)
      guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
      filter.setValue(Data(text.utf8), forKey: "inputMessage")
      filter.setValue("M", forKey: "inputCorrectionLevel")
      guard let image = filter.outputImage else { return nil }
      let extent = image.extent.integral
      let width = Int(extent.width)
      let height = Int(extent.height)
      guard width > 0, width == height, width <= 256 else { return nil }
      var pixels = [UInt8](repeating: 0, count: width * height * 4)
      let context = CIContext(options: [.useSoftwareRenderer: true])
      context.render(
        image,
        toBitmap: &pixels,
        rowBytes: width * 4,
        bounds: extent,
        format: .RGBA8,
        colorSpace: CGColorSpaceCreateDeviceRGB()
      )
      // CoreImage's origin is bottom left; rows come out top first in the bitmap.
      return (0 ..< height).map { row in
        (0 ..< width).map { column in pixels[(row * width + column) * 4] < 128 }
      }
    #else
      _ = text
      return nil
    #endif
  }

  /// Two module rows per text line with a 2-module quiet zone, drawn black (`ESC[30m`) on white (`ESC[47m`).
  public static func render(_ matrix: [[Bool]], quietZone: Int = 2) -> [String] {
    let size = matrix.count + quietZone * 2
    func dark(_ row: Int, _ column: Int) -> Bool {
      let (r, c) = (row - quietZone, column - quietZone)
      guard r >= 0, c >= 0, r < matrix.count, c < matrix.count else { return false }
      return matrix[r][c]
    }
    return stride(from: 0, to: size, by: 2).map { row in
      let cells = (0 ..< size).map { column -> String in
        switch (dark(row, column), dark(row + 1, column)) {
        case (true, true): "█"
        case (true, false): "▀"
        case (false, true): "▄"
        case (false, false): " "
        }
      }
      return "\u{1B}[30;47m" + cells.joined() + "\u{1B}[0m"
    }
  }

  /// The printable QR code for pairing with `host` and `code`, or nil.
  public static func lines(host: String, code: String) -> [String]? {
    matrix(PairingLink(host: host, code: code).string).map { render($0) }
  }
}

extension TamokCommandLine {
  /// `tamok-host pair` (TAM-50): the phone's camera reads the address and code from this. Only on a terminal,
  /// because it draws with escape colours.
  static func printPairingQR(host: String, code: String) {
    guard isatty(STDOUT_FILENO) != 0, let lines = PairingQR.lines(host: host, code: code) else { return }
    print("\nOr scan this with Tamok on your iPhone:\n")
    lines.forEach { print($0) }
  }
}
