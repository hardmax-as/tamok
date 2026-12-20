#if canImport(CoreImage)
  import CoreImage
#endif
import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// `tamok-host pair` prints a QR code of a pairing link (TAM-50).
@Suite(.timeLimit(.minutes(5)))
struct PairingQRTests {
  #if canImport(CoreImage)
    @Test func theQRCodeHoldsThePairingLinkAndDecodesBack() throws {
      let expected = PairingLink(host: "https://mac.tail0.ts.net:8443", code: "ABCD2345")
      let matrix = try #require(PairingQR.matrix(expected.string))
      #expect(matrix.count >= 21 && matrix.allSatisfy { $0.count == matrix.count })
      // Draw the modules back into an image and let CoreImage's detector read it.
      let scale = 8
      let quiet = 4
      let side = (matrix.count + quiet * 2) * scale
      var pixels = [UInt8](repeating: 255, count: side * side)
      for (row, modules) in matrix.enumerated() {
        for (column, dark) in modules.enumerated() where dark {
          for dy in 0 ..< scale {
            for dx in 0 ..< scale {
              pixels[((row + quiet) * scale + dy) * side + (column + quiet) * scale + dx] = 0
            }
          }
        }
      }
      let image = CIImage(
        bitmapData: Data(pixels), bytesPerRow: side, size: CGSize(width: side, height: side), format: .L8,
        colorSpace: CGColorSpaceCreateDeviceGray()
      )
      let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil))
      let decoded = detector.features(in: image).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
      #expect(decoded == [expected.string])
      #expect(PairingLink(string: decoded.first ?? "") == expected)
    }
  #endif

  @Test func renderingUsesTwoModuleRowsPerLineWithAQuietZone() {
    let lines = PairingQR.render([[true, false], [false, true]], quietZone: 1)
    #expect(lines.count == 2)
    #expect(lines[0] == "\u{1B}[30;47m" + " ▄  " + "\u{1B}[0m")
    #expect(lines[1] == "\u{1B}[30;47m" + "  ▀ " + "\u{1B}[0m")
  }
}
