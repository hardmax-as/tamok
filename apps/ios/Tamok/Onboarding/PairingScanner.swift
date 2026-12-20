import SwiftUI
import Vision
import VisionKit

/// Scans the QR code `tamok-host pair` prints (TAM-50) with VisionKit's `DataScannerViewController`, a system
/// framework (no dependency; verified in the iOS 27.2 SDK, docs/versions/2026-11-28-visionkit-data-scanner.md).
/// Only QR codes; the first `tamok://pair` link ends the scan. Nothing is recorded or kept.
struct PairingScanner: UIViewControllerRepresentable {
  /// Gets each QR payload; returns true when it was a pairing link and the scan can end.
  let onScan: (String) -> Bool

  /// False on the Simulator and on devices without the Neural Engine: the Scan button is not shown then.
  static var isSupported: Bool {
    DataScannerViewController.isSupported
  }

  func makeUIViewController(context: Context) -> DataScannerViewController {
    let scanner = DataScannerViewController(
      recognizedDataTypes: [.barcode(symbologies: [.qr])],
      qualityLevel: .balanced,
      recognizesMultipleItems: false,
      isHighFrameRateTrackingEnabled: false,
      isPinchToZoomEnabled: true,
      isGuidanceEnabled: true,
      isHighlightingEnabled: true
    )
    scanner.delegate = context.coordinator
    return scanner
  }

  func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
    // Asks for camera access the first time (NSCameraUsageDescription); fails quietly when it is refused.
    if !scanner.isScanning, !context.coordinator.finished {
      try? scanner.startScanning()
    }
  }

  static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator _: Coordinator) {
    scanner.stopScanning()
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(onScan: onScan)
  }

  final class Coordinator: NSObject, DataScannerViewControllerDelegate {
    let onScan: (String) -> Bool
    var finished = false

    init(onScan: @escaping (String) -> Bool) {
      self.onScan = onScan
    }

    func dataScanner(
      _ scanner: DataScannerViewController,
      didAdd addedItems: [RecognizedItem],
      allItems _: [RecognizedItem]
    ) {
      guard !finished else { return }
      for item in addedItems {
        guard case let .barcode(barcode) = item, let payload = barcode.payloadStringValue else { continue }
        if onScan(payload) {
          finished = true
          scanner.stopScanning()
          return
        }
      }
    }
  }
}

/// The scanner as a sheet with a short explanation and Cancel.
struct PairingScannerSheet: View {
  let onScan: (String) -> Bool
  @Environment(\.dismiss) private var dismiss
  @State private var rejected = false

  var body: some View {
    NavigationStack {
      PairingScanner { text in
        if onScan(text) {
          dismiss()
          return true
        }
        rejected = true
        return false
      }
      .ignoresSafeArea(edges: .bottom)
      .safeAreaInset(edge: .bottom) {
        Text(
          rejected
            ? "That is not a Tamok pairing code."
            : "Point the camera at the QR code in Tamok Workspace (or `tamok-host pair`)."
        )
        .font(.hanken(.callout, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .padding(14)
        .frame(maxWidth: .infinity)
        .background(Palette.card)
      }
      .navigationTitle("Scan pairing code")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
      }
    }
  }
}
