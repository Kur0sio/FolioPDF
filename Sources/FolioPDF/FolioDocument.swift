import AppKit
import PDFKit

enum FolioError: LocalizedError {
    case invalidPDF, failedToSave, cannotAssemble

    var errorDescription: String? {
        switch self {
        case .invalidPDF: return "This file could not be opened as a PDF."
        case .failedToSave: return "Folio could not write this PDF."
        case .cannotAssemble: return "This PDF does not allow changes to its pages."
        }
    }
}

@objc(FolioDocument)
final class FolioDocument: NSDocument {
    private(set) var pdf = PDFDocument()
    private(set) weak var reader: ReaderController?

    private var encryptedSource: Data?
    private var password = ""
    private var needsFontStreamRepair = false

    var canAnnotate: Bool { !pdf.isLocked && pdf.allowsCommenting }
    var canAssemble: Bool { !pdf.isLocked && pdf.allowsDocumentAssembly }
    var canReplaceText: Bool { !pdf.isLocked && pdf.allowsDocumentChanges }
    var canEditBoxes: Bool { !pdf.isLocked && (pdf.allowsFormFieldEntry || pdf.allowsCommenting) }
    var canSave: Bool { canAnnotate || canAssemble || canReplaceText || pdf.allowsFormFieldEntry }

    var requestPassword: (Bool) -> String? = FolioDocument.promptPassword

    private static func promptPassword(retry: Bool) -> String? {
        let prompt = { () -> String? in
            let dialog = NSAlert()
            dialog.messageText = "Unlock PDF"
            dialog.informativeText = retry ? "That password did not unlock this PDF. Try again." : "Enter the password for this PDF."
            dialog.addButton(withTitle: "Unlock")
            dialog.addButton(withTitle: "Cancel")
            let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
            dialog.accessoryView = field
            dialog.window.initialFirstResponder = field
            return dialog.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
        }
        return Thread.isMainThread ? prompt() : DispatchQueue.main.sync(execute: prompt)
    }

    private func openPDF(_ data: Data) throws -> (PDFDocument, String) {
        guard let document = PDFDocument(data: data) else { throw FolioError.invalidPDF }
        var password = ""
        var retry = false
        while document.isLocked {
            guard let input = requestPassword(retry) else { throw CocoaError(.userCancelled) }
            password = input
            _ = document.unlock(withPassword: input)
            retry = true
        }
        guard document.pageCount > 0 else { throw FolioError.invalidPDF }
        return (document, password)
    }

    override func read(from data: Data, ofType typeName: String) throws {
        let (document, credential) = try openPDF(data)
        pdf = document
        password = credential
        needsFontStreamRepair = false
        encryptedSource = document.isEncrypted ? data : nil
        reader?.reloadPDF()
    }

    private func preservingProtection(_ data: Data) throws -> Data {
        guard let source = encryptedSource else {
            return needsFontStreamRepair ? try PDFJob.run(data, extra: Data()) { _ in [:] } : data
        }
        let result = try PDFJob.run(data, extra: source) { path in
            ["copyEncryption": path, "encryptionFilePassword": password, "password": password]
        }
        guard let check = PDFDocument(data: result), check.isEncrypted else { throw FolioError.failedToSave }
        return result
    }

    override func save(_ sender: Any?) {
        reader?.finishTextEdit()
        super.save(sender)
    }

    override func saveAs(_ sender: Any?) {
        reader?.finishTextEdit()
        super.saveAs(sender)
    }

    private func representation(of page: PDFPage? = nil) -> Data? {
        let encode = { [self] in
            if let page { return page.dataRepresentation }
            return pdf.dataRepresentation()
        }
        if let reader { return reader.withNativeMarkup(on: page, encode) }
        return encode()
    }

    override func data(ofType typeName: String) throws -> Data {
        guard canSave, let data = representation() else { throw FolioError.failedToSave }
        return try preservingProtection(data)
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
        let printingDocument: PDFDocument
        if reader?.hasLiveMarkup == true {
            guard pdf.allowsPrinting, let data = representation(),
                  let snapshot = PDFDocument(data: try preservingProtection(data)),
                  !snapshot.isLocked || snapshot.unlock(withPassword: password) else {
                throw FolioError.failedToSave
            }
            if snapshot.isEncrypted && !password.isEmpty { _ = snapshot.unlock(withPassword: password) }
            printingDocument = snapshot
        } else {
            printingDocument = pdf
        }
        guard let operation = printingDocument.printOperation(for: info, scalingMode: .pageScaleToFit, autoRotate: true) else {
            throw FolioError.failedToSave
        }
        return operation
    }

    func editTextBox(_ annotation: PDFAnnotation, on page: PDFPage, text: String) {
        let rtl = PDFTextDirection.isRightToLeft(text)
        let font = rtl ? PDFTextDirection.font(for: text, preferred: annotation.font ?? .systemFont(ofSize: 12)) : annotation.font
        applyTextBoxEdit(annotation, on: page, text: text, font: font, alignment: rtl ? .right : annotation.alignment)
    }

    private func applyTextBoxEdit(_ annotation: PDFAnnotation, on page: PDFPage, text: String,
                                  font: NSFont?, alignment: NSTextAlignment) {
        guard page.document === pdf, !pdf.isLocked, annotation.canEditBox(in: pdf),
              page.annotations.contains(where: { $0 === annotation }) else { return }
        let previous = annotation.boxText ?? ""
        guard text != previous else { return }
        let previousFont = annotation.font
        let previousAlignment = annotation.alignment
        if previousFont != font { annotation.font = font }
        if previousAlignment != alignment { annotation.alignment = alignment }
        if PDFTextDirection.isRightToLeft(text) { needsFontStreamRepair = true }
        if annotation.isTextBoxWidget {
            annotation.widgetStringValue = text
        } else {
            annotation.contents = text
        }
        undoManager?.registerUndo(withTarget: self) { document in
            document.applyTextBoxEdit(annotation, on: page, text: previous, font: previousFont, alignment: previousAlignment)
        }
        undoManager?.setActionName("Edit Text Box")
        reader?.annotationsChanged(on: [page])
    }

    func toggleAnswer(on page: PDFPage, in bounds: CGRect) {
        guard page.document === pdf else { return }
        if let mark = page.annotations.first(where: { PrintedAnswer.isMark($0) && $0.bounds == bounds }) {
            changeAnnotations([(page, mark)], adding: false, name: "Clear Answer")
        } else {
            addAnnotations([(page, PrintedAnswer.mark(in: bounds))], name: "Mark Answer")
        }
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

    private func install(_ next: PDFDocument, showing index: Int, name: String) {
        let previous = pdf
        let previousIndex = reader?.currentPageIndex ?? 0
        pdf = next
        reader?.reloadPDF(showing: index)
        undoManager?.registerUndo(withTarget: self) { document in
            document.install(previous, showing: previousIndex, name: name)
        }
        undoManager?.setActionName(name)
    }

    private func install(_ data: Data, showing index: Int, name: String) throws {
        let protected = try preservingProtection(data)
        guard let next = PDFDocument(data: protected),
              !next.isLocked || next.unlock(withPassword: password), next.pageCount > 0 else {
            throw FolioError.failedToSave
        }
        // Restore owner access as well on encrypted documents that allow opening without a password.
        if next.isEncrypted && !password.isEmpty { _ = next.unlock(withPassword: password) }
        install(next, showing: index, name: name)
    }

    private func assemble(_ parts: [[String: String]], extra: Data = Data(), showing index: Int, name: String) throws {
        guard canAssemble, let input = representation() else { throw FolioError.cannotAssemble }
        let merged = try PDFJob.run(input, extra: extra) { path in
            let pages = parts.map { part -> [String: String] in
                var entry = part
                if entry["file"] == "extra" { entry["file"] = path }
                return entry
            }
            return ["password": password, "pages": pages]
        }
        try install(merged, showing: index, name: name)
    }

    func movePage(from source: Int, to destination: Int) {
        let count = pdf.pageCount
        guard canAssemble, source != destination, (0..<count).contains(source), (0..<count).contains(destination) else { return }
        var order = Array(1...count)
        order.insert(order.remove(at: source), at: destination)
        do {
            try assemble([["file": ".", "range": order.map(String.init).joined(separator: ",")]], showing: destination, name: "Move Page")
        } catch { presentError(error) }
    }

    func deletePage(at index: Int) {
        let count = pdf.pageCount
        guard canAssemble, count > 1, (0..<count).contains(index) else { return }
        let order = (1...count).filter { $0 != index + 1 }.map(String.init).joined(separator: ",")
        do {
            try assemble([["file": ".", "range": order]], showing: min(index, count - 2), name: "Delete Page")
        } catch { presentError(error) }
    }

    func insertPDF(_ data: Data, at index: Int) throws {
        guard canAssemble, (0...pdf.pageCount).contains(index) else { throw FolioError.cannotAssemble }
        let (source, credential) = try openPDF(data)
        guard source.allowsDocumentAssembly, source.allowsCopying else { throw FolioError.cannotAssemble }
        var parts: [[String: String]] = []
        if index > 0 { parts.append(["file": ".", "range": "1-\(index)"]) }
        parts.append(["file": "extra", "password": credential])
        if index < pdf.pageCount { parts.append(["file": ".", "range": "\(index + 1)-z"]) }
        try assemble(parts, extra: data, showing: index, name: "Insert PDF")
    }

    func replaceText(on page: PDFPage, in region: CGRect, with text: String,
                     attributes: [NSAttributedString.Key: Any]) throws {
        let index = pdf.index(for: page)
        try replaceText([index: [PDFTextLine(bounds: region, text: text, attributes: attributes)]], showing: index)
    }

    func replaceText(_ edits: [Int: [PDFTextLine]], showing index: Int) throws {
        guard !edits.isEmpty else { return }
        guard canReplaceText, var result = representation() else { throw FolioError.failedToSave }
        for pageIndex in edits.keys.sorted() {
            guard (0..<pdf.pageCount).contains(pageIndex), let page = pdf.page(at: pageIndex),
                  let lines = edits[pageIndex], !lines.isEmpty else { throw FolioError.invalidPDF }
            result = try replacePageText(lines, on: page, at: pageIndex, in: result)
        }
        try install(result, showing: index, name: "Edit PDF Text")
    }

    private func replacePageText(_ lines: [PDFTextLine], on page: PDFPage, at index: Int, in input: Data) throws -> Data {
        let crop = page.bounds(for: .cropBox)
        let edits = try lines.map { line in
            let rect = line.bounds.standardized.intersection(crop)
            guard !rect.isEmpty else { throw PDFEditError("Select an editable area on the page.") }
            if page.annotations.contains(where: { $0.bounds.intersects(rect) && $0.type?.contains("Widget") == true }) {
                throw PDFEditError("An edited line overlaps a form field. Use Select to edit the field.")
            }
            return PDFTextLine(bounds: rect, text: line.text, attributes: line.attributes)
        }
        guard let singlePage = representation(of: page),
              let draft = PDFDocument(data: singlePage), let target = draft.page(at: 0) else {
            throw FolioError.failedToSave
        }
        // Apply redactions to an isolated page. Only its painting replaces the original page's painting.
        for annotation in target.annotations { target.removeAnnotation(annotation) }
        for edit in edits {
            let mark = PDFAnnotation(bounds: edit.bounds, forType: PDFAnnotationSubtype(rawValue: "Redact"), withProperties: nil)
            mark.markupType = .redact
            target.addAnnotation(mark)
        }
        guard let applied = draft.dataRepresentation(), let clean = PDFDocument(data: applied),
              let cleanedPage = clean.page(at: 0), cleanedPage.annotations.count == edits.count else {
            throw PDFEditError("Folio could not replace the selected content.")
        }
        for annotation in cleanedPage.annotations { cleanedPage.removeAnnotation(annotation) }
        guard let base = clean.dataRepresentation() else { throw FolioError.failedToSave }
        let stamp = try PageText.overlay(on: page, lines: edits)
        return try PDFJob.run(input, extra: base, replacement: (index, stamp)) { _ in ["password": password] }
    }
}
