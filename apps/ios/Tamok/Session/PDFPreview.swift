import PDFKit
import SwiftUI

struct PDFPreview: UIViewRepresentable {
  let data: Data

  func makeUIView(context: Context) -> PDFView {
    let view = ReadOnlyPDFView()
    view.autoScales = true
    if let document = PDFDocument(data: data), document.pageCount > 0, !document.isLocked {
      document.delegate = context.coordinator
      view.document = document
      view.delegate = context.coordinator
      view.isInMarkupMode = false
    } else {
      let label = UILabel()
      label.text = "This PDF could not be opened."
      label.textAlignment = .center
      label.frame = view.bounds
      label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      view.addSubview(label)
    }
    return view
  }

  func updateUIView(_: PDFView, context _: Context) {}
  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  final class Coordinator: NSObject, PDFViewDelegate, PDFDocumentDelegate {
    nonisolated func `class`(forAnnotationType annotationType: String) -> AnyClass {
      let subtype = annotationType.hasPrefix("/") ? String(annotationType.dropFirst()) : annotationType
      return subtype == "Widget" ? ReadOnlyWidget.self : PDFAnnotation.self
    }

    func pdfViewWillClick(onLink _: PDFView, with _: URL) {}
  }

  final nonisolated class ReadOnlyWidget: PDFAnnotation {
    override var isReadOnly: Bool {
      get { true }
      set {}
    }
  }

  final class ReadOnlyPDFView: PDFView {
    override func perform(_ action: PDFAction) {
      if action is PDFActionGoTo {
        super.perform(action)
      }
    }
  }
}
