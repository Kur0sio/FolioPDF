import PDFKit
import XCTest
@testable import FolioPDF

final class EditingTests: XCTestCase {
    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "pdf", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func testReplaceRotatedWordAndUndo() throws {
        let document = FolioDocument()
        try document.read(from: fixture("base"), ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        page.rotation = 90
        page.setBounds(CGRect(x: 10, y: 35, width: 370, height: 255), for: .cropBox)
        let selection = try XCTUnwrap(document.pdf.findString("120", withOptions: []).first)
        let rect = selection.bounds(for: page)
        let undo = try XCTUnwrap(document.undoManager)
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        try document.replaceText(on: page, in: rect, with: "985", attributes: [:])
        undo.endUndoGrouping()
        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        let editedPage = try XCTUnwrap(saved.page(at: 0))
        XCTAssertEqual(editedPage.rotation, 90)
        XCTAssertTrue(saved.findString("120", withOptions: []).isEmpty)
        let edited = try XCTUnwrap(saved.findString("985", withOptions: []).first)
        XCTAssertTrue(rect.insetBy(dx: -1, dy: -1).contains(edited.bounds(for: editedPage).center))
        XCTAssertEqual(editedPage.annotations.first?.fieldName, "reference")
        undo.undo()
        XCTAssertFalse(document.pdf.findString("120", withOptions: []).isEmpty)
        undo.redo()
        XCTAssertFalse(document.pdf.findString("985", withOptions: []).isEmpty)
    }

    @MainActor
    func testInlineTextFieldInPDFCanvas() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let canvas = try XCTUnwrap(window.contentView)
        let view = MarkupView(frame: canvas.bounds)
        canvas.addSubview(view)
        view.addTextLayer(to: canvas)
        view.tool = .replace
        let pdf = try XCTUnwrap(PDFDocument(data: fixture("base")))
        view.document = pdf
        view.autoScales = true
        canvas.layoutSubtreeIfNeeded()
        let page = try XCTUnwrap(pdf.page(at: 0))
        view.go(to: page)
        let word = try XCTUnwrap(pdf.findString("120", withOptions: []).first)
        let point = view.convert(view.convert(word.bounds(for: page).center, from: page), to: nil)
        let layer = try XCTUnwrap(canvas.hitTest(canvas.convert(point, from: nil)) as? InlineTextLayer)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point,
                                                   modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        layer.mouseDown(with: click)
        let field = try XCTUnwrap(layer.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(field.currentEditor()?.string, "Original total 120 dollars.")
        XCTAssertNil(window.attachedSheet)
        var committed: String?
        view.onTextEdit = { _, _, text in committed = text }
        field.currentEditor()?.string = "Revised total 985 dollars."
        view.finishInlineEdit()
        XCTAssertEqual(committed, "Revised total 985 dollars.")
        XCTAssertNil(layer.subviews.compactMap { $0 as? NSTextField }.first)

        let widget = try XCTUnwrap(page.annotations.first { $0.isTextBoxWidget })
        let widgetPoint = view.convert(view.convert(widget.bounds.center, from: page), to: nil)
        let widgetClick = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: widgetPoint,
                                                         modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                         context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        layer.mouseDown(with: widgetClick)
        let box = try XCTUnwrap(layer.subviews.compactMap { $0 as? NSTextField }.first)
        XCTAssertEqual(box.currentEditor()?.string, "A-102")
        var editedWidget: PDFAnnotation?
        view.onBoxEdit = { _, annotation, value in
            editedWidget = annotation
            committed = value
        }
        box.currentEditor()?.string = "A-203"
        view.finishInlineEdit()
        XCTAssertTrue(editedWidget === widget)
        XCTAssertEqual(committed, "A-203")
    }

    func testSelectInlineTextByPagePosition() throws {
        let pdf = try XCTUnwrap(PDFDocument(data: fixture("base")))
        let page = try XCTUnwrap(pdf.page(at: 0))
        let word = try XCTUnwrap(pdf.findString("120", withOptions: []).first)
        let position = word.bounds(for: page).center
        let lines = PageText.lines(on: page)
        let line = try XCTUnwrap(PageText.line(at: position, in: lines, scale: 2))
        XCTAssertTrue(line.text.contains("120"))
        XCTAssertNil(PageText.line(at: CGPoint(x: 0, y: 0), in: lines, scale: 2))
    }

    func testApplyEditsAcrossPages() throws {
        let document = FolioDocument()
        try document.read(from: fixture("base"), ofType: "com.adobe.pdf")
        let selection = try XCTUnwrap(document.pdf.findString("120", withOptions: []).first)
        let original = try XCTUnwrap(document.pdf.findString("Original", withOptions: []).first)
        let firstPage = try XCTUnwrap(document.pdf.page(at: 0))
        XCTAssertTrue(PageText.lines(on: firstPage).contains { $0.text.contains("120") })
        try document.replaceText([
            0: [PDFTextLine(bounds: selection.bounds(for: firstPage), text: "985", attributes: [:]),
                PDFTextLine(bounds: original.bounds(for: firstPage), text: "Revised", attributes: [:])],
            1: [PDFTextLine(bounds: CGRect(x: 112, y: 210, width: 32, height: 23), text: "555", attributes: [:])]
        ], showing: 0)
        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        XCTAssertTrue(saved.findString("120", withOptions: []).isEmpty)
        XCTAssertTrue(saved.findString("Original", withOptions: []).isEmpty)
        XCTAssertFalse(saved.findString("985", withOptions: []).isEmpty)
        XCTAssertFalse(saved.findString("Revised", withOptions: []).isEmpty)
        XCTAssertEqual(saved.findString("555", withOptions: []).first?.pages.first, saved.page(at: 1))
    }

    func testArabicPageTextAndFormRoundTrip() throws {
        XCTAssertTrue(PDFTextDirection.isRightToLeft("2026 — مرحبا بالعالم"))
        XCTAssertFalse(PDFTextDirection.isRightToLeft("Reference — مرحبا"))
        let document = FolioDocument()
        try document.read(from: fixture("base"), ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        let widget = try XCTUnwrap(page.annotations.first { $0.isTextBoxWidget })
        document.editTextBox(widget, on: page, text: "الاسم أحمد")
        let line = try XCTUnwrap(PageText.lines(on: page).first)
        let replacement = "مرحبا بالعالم ١٢٣"
        try document.replaceText(on: page, in: line.bounds, with: replacement, attributes: line.attributes)
        let data = try document.data(ofType: "com.adobe.pdf")
        let saved = try XCTUnwrap(PDFDocument(data: data))
        let savedPage = try XCTUnwrap(saved.page(at: 0))
        XCTAssertEqual(savedPage.annotations.first { $0.isTextBoxWidget }?.widgetStringValue, "الاسم أحمد")
        XCTAssertTrue((savedPage.string ?? "").contains(replacement), String(reflecting: savedPage.string))
    }

    func testSaveTextBoxValues() throws {
        let document = FolioDocument()
        try document.read(from: fixture("base"), ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 0))
        let widget = try XCTUnwrap(page.annotations.first { $0.isTextBoxWidget })
        let textBox = PDFAnnotation(bounds: CGRect(x: 32, y: 30, width: 120, height: 30),
                                    forType: .freeText, withProperties: nil)
        textBox.contents = "Old caption"
        page.addAnnotation(textBox)
        document.editTextBox(widget, on: page, text: "A-203")
        document.editTextBox(textBox, on: page, text: "New caption")
        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        let annotations = try XCTUnwrap(saved.page(at: 0)).annotations
        XCTAssertEqual(annotations.first { $0.isTextBoxWidget }?.widgetStringValue, "A-203")
        XCTAssertEqual(annotations.first { $0.isFreeTextBox }?.contents, "New caption")
    }

    func testReplaceTextOnImageOnlyPage() throws {
        let document = FolioDocument()
        try document.read(from: fixture("base"), ofType: "com.adobe.pdf")
        let page = try XCTUnwrap(document.pdf.page(at: 1))
        let rect = CGRect(x: 112, y: 210, width: 32, height: 23)
        XCTAssertEqual(PageText.recognize(on: page, in: rect), "340")
        try document.replaceText(on: page, in: rect, with: "555", attributes: [:])
        let saved = try XCTUnwrap(PDFDocument(data: document.data(ofType: "com.adobe.pdf")))
        XCTAssertFalse(saved.findString("555", withOptions: []).isEmpty)
        let edited = try XCTUnwrap(saved.page(at: 1))
        XCTAssertEqual(PageText.recognize(on: edited, in: rect), "555")
    }

    func testInsertIntoPasswordProtectedForm() throws {
        let document = FolioDocument()
        document.requestPassword = { retry in retry ? "sample-user" : "incorrect" }
        try document.read(from: fixture("locked"), ofType: "com.adobe.pdf")
        try document.insertPDF(fixture("extra"), at: 1)
        let output = try document.data(ofType: "com.adobe.pdf")
        for password in ["sample-user", "sample-owner"] {
            let saved = try XCTUnwrap(PDFDocument(data: output))
            XCTAssertTrue(saved.isLocked)
            XCTAssertTrue(saved.unlock(withPassword: password))
            let page = try XCTUnwrap(saved.page(at: 1))
            let field = try XCTUnwrap(page.annotations.first)
            XCTAssertEqual(field.fieldName, "extra")
            XCTAssertEqual(field.widgetStringValue, "B-203")
            var form: CGPDFDictionaryRef?
            var fields: CGPDFArrayRef?
            let catalog = try XCTUnwrap(saved.documentRef?.catalog)
            XCTAssertTrue(CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form))
            XCTAssertTrue(CGPDFDictionaryGetArray(try XCTUnwrap(form), "Fields", &fields))
            XCTAssertEqual(CGPDFArrayGetCount(try XCTUnwrap(fields)), 2)
        }
    }

    func testRestrictedAndCancelledOpen() throws {
        let document = FolioDocument()
        document.requestPassword = { _ in "reader" }
        try document.read(from: fixture("restricted"), ofType: "com.adobe.pdf")
        XCTAssertFalse(document.canReplaceText)
        XCTAssertFalse(document.canAnnotate)
        XCTAssertFalse(document.canAssemble)
        document.requestPassword = { _ in nil }
        XCTAssertThrowsError(try document.read(from: fixture("locked"), ofType: "com.adobe.pdf")) { error in
            XCTAssertEqual((error as NSError).code, NSUserCancelledError)
        }
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
