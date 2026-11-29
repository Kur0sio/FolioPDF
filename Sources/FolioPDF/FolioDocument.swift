import AppKit
import PDFKit

enum FolioError: LocalizedError {
    case invalidPDF, lockedPDF, failedToSave, cannotAssemble, readOnly

    var errorDescription: String? {
        switch self {
        case .invalidPDF: return "This file could not be opened as a PDF."
        case .lockedPDF: return "This PDF requires a password before Folio can open it."
        case .failedToSave: return "Folio could not write this PDF."
        case .cannotAssemble: return "This PDF does not allow changes to its pages."
        case .readOnly: return "Folio opens encrypted PDFs in read-only mode."
        }
    }
}

@objc(FolioDocument)
final class FolioDocument: NSDocument {
    private(set) var pdf = PDFDocument()
    private(set) weak var reader: ReaderController?

    var canAnnotate: Bool { !pdf.isEncrypted && pdf.allowsCommenting }
    var canAssemble: Bool { !pdf.isEncrypted && pdf.allowsDocumentAssembly }

    override func read(from data: Data, ofType typeName: String) throws {
        guard let document = PDFDocument(data: data) else { throw FolioError.invalidPDF }
        guard !document.isLocked else { throw FolioError.lockedPDF }
        guard document.pageCount > 0 else { throw FolioError.invalidPDF }
        pdf = document
        reader?.reloadPDF()
    }

    override func data(ofType typeName: String) throws -> Data {
        guard !pdf.isEncrypted else { throw FolioError.readOnly }
        guard let data = pdf.dataRepresentation() else { throw FolioError.failedToSave }
        return data
    }

    override func makeWindowControllers() {
        let controller = ReaderController(document: self)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.contentMinSize = NSSize(width: 720, height: 480)
        window.contentViewController = controller
        window.setContentSize(NSSize(width: 1100, height: 760))
        window.center()
        window.setFrameAutosaveName("FolioReader")
        reader = controller
        addWindowController(NSWindowController(window: window))
    }

    override func printOperation(withSettings printSettings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        let info = printInfo.copy() as! NSPrintInfo
        info.dictionary().addEntries(from: printSettings)
        guard let operation = pdf.printOperation(for: info, scalingMode: .pageScaleToFit, autoRotate: true) else {
            throw FolioError.failedToSave
        }
        return operation
    }

    func addAnnotations(_ items: [(PDFPage, PDFAnnotation)], name: String) {
        changeAnnotations(items, adding: true, name: name)
    }

    func removeAnnotation(_ annotation: PDFAnnotation, from page: PDFPage) {
        changeAnnotations([(page, annotation)], adding: false, name: "Remove Annotation")
    }

    private func changeAnnotations(_ items: [(PDFPage, PDFAnnotation)], adding: Bool, name: String) {
        guard canAnnotate, !items.isEmpty else { return }
        for (page, annotation) in items {
            if adding { page.addAnnotation(annotation) } else { page.removeAnnotation(annotation) }
        }
        undoManager?.registerUndo(withTarget: self) { document in
            document.changeAnnotations(items, adding: !adding, name: name)
        }
        undoManager?.setActionName(name)
        reader?.annotationsChanged(on: items.map { $0.0 })
    }

    func rotate(_ page: PDFPage, by degrees: Int) {
        guard canAssemble else { return }
        reader?.prepareForPageChange()
        page.rotation = (page.rotation + degrees + 360) % 360
        undoManager?.registerUndo(withTarget: self) { document in
            document.rotate(page, by: -degrees)
        }
        undoManager?.setActionName("Rotate Page")
        reader?.pagesChanged(showing: page)
    }

    func movePage(from source: Int, to destination: Int) {
        guard canAssemble, source != destination,
              (0..<pdf.pageCount).contains(source), (0..<pdf.pageCount).contains(destination),
              let page = pdf.page(at: source) else { return }
        reader?.prepareForPageChange()
        pdf.removePage(at: source)
        pdf.insert(page, at: destination)
        undoManager?.registerUndo(withTarget: self) { document in
            document.movePage(from: destination, to: source)
        }
        undoManager?.setActionName("Move Page")
        reader?.pagesChanged(showing: page)
    }

    func deletePage(at index: Int) {
        guard pdf.pageCount > 1 else { return }
        removePages(at: index, count: 1, name: "Delete Page")
    }

    func insertPDF(_ other: PDFDocument, at index: Int) throws {
        guard canAssemble, !other.isLocked, other.allowsDocumentAssembly else {
            throw FolioError.cannotAssemble
        }
        let pages = try (0..<other.pageCount).map { position in
            guard let page = other.page(at: position)?.copy() as? PDFPage else {
                throw FolioError.invalidPDF
            }
            return page
        }
        guard !pages.isEmpty else { throw FolioError.invalidPDF }
        insertPages(pages, at: index, name: "Insert PDF")
    }

    private func insertPages(_ pages: [PDFPage], at index: Int, name: String) {
        guard canAssemble, (0...pdf.pageCount).contains(index) else { return }
        reader?.prepareForPageChange()
        for (offset, page) in pages.enumerated() {
            pdf.insert(page, at: index + offset)
        }
        undoManager?.registerUndo(withTarget: self) { document in
            document.removePages(at: index, count: pages.count, name: name)
        }
        undoManager?.setActionName(name)
        reader?.pagesChanged(showing: pages.first)
    }

    private func removePages(at index: Int, count: Int, name: String) {
        guard canAssemble, index >= 0, index + count <= pdf.pageCount, pdf.pageCount > count else { return }
        let pages = (index..<(index + count)).compactMap { pdf.page(at: $0) }
        guard pages.count == count else { return }
        reader?.prepareForPageChange()
        for _ in pages { pdf.removePage(at: index) }
        undoManager?.registerUndo(withTarget: self) { document in
            document.insertPages(pages, at: index, name: name)
        }
        undoManager?.setActionName(name)
        reader?.pagesChanged(showing: pdf.page(at: min(index, pdf.pageCount - 1)))
    }
}
