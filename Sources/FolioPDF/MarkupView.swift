import AppKit
import PDFKit
import QuartzCore

enum MarkupTool: String, CaseIterable {
    case pointer = "Select"
    case note = "Note"
    case text = "Text"
    case replace = "Replace"
    case ink = "Pen"
    case eraser = "Erase"
}

final class MarkupView: PDFView, NSTextFieldDelegate {
    static let inkColor = NSColor(calibratedRed: 0.11, green: 0.31, blue: 0.74, alpha: 1)
    static let inkWidth: CGFloat = 2.5

    var tool: MarkupTool = .pointer {
        didSet {
            textLayer.isHidden = tool != .replace
            window?.invalidateCursorRects(for: self)
        }
    }
    fileprivate lazy var textLayer = InlineTextLayer(pdfView: self)

    func addTextLayer(to container: NSView) {
        textLayer.isHidden = tool != .replace
        textLayer.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(textLayer, positioned: .above, relativeTo: self)
        NSLayoutConstraint.activate([
            textLayer.leadingAnchor.constraint(equalTo: leadingAnchor),
            textLayer.trailingAnchor.constraint(equalTo: trailingAnchor),
            textLayer.topAnchor.constraint(equalTo: topAnchor),
            textLayer.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    var onPoint: ((MarkupTool, PDFPage, CGPoint) -> Void)?
    var onStroke: ((PDFPage, [CGPoint]) -> Void)?
    var onTextEdit: ((PDFPage, PDFTextLine, String) -> Void)?
    var onBoxEdit: ((PDFPage, PDFAnnotation, String) -> Void)?
    private var inlineEdit: (page: PDFPage, line: PDFTextLine, annotation: PDFAnnotation?, field: NSTextField)?
    private var cachedPage: PDFPage?
    private var cachedLines: [PDFTextLine] = []

    private var strokePage: PDFPage?
    private var strokePoints: [CGPoint] = []
    private var preview: CAShapeLayer?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let target = super.hitTest(point)
        guard target != nil, tool != .pointer, tool != .replace,
              page(for: convert(point, from: superview), nearest: false) != nil else { return target }
        // PDFKit's page subviews handle selection in pointer mode.
        return self
    }

    override func resetCursorRects() {
        if tool == .pointer { super.resetCursorRects() }
        else { addCursorRect(visibleRect, cursor: (tool == .text || tool == .replace) ? .iBeam : .crosshair) }
    }

    override func scrollWheel(with event: NSEvent) {
        if tool != .pointer, let scroll = documentView?.enclosingScrollView {
            scroll.scrollWheel(with: event)
            positionInlineEditInLayer()
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard tool != .pointer else {
            super.mouseDown(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard let page = page(for: point, nearest: false) else { return }
        let pagePoint = convert(point, to: page)
        guard tool == .ink else {
            onPoint?(tool, page, pagePoint)
            return
        }
        strokePage = page
        strokePoints = [pagePoint]
        wantsLayer = true
        let shape = CAShapeLayer()
        shape.frame = bounds
        shape.fillColor = nil
        shape.strokeColor = Self.inkColor.cgColor
        shape.lineWidth = Self.inkWidth * scaleFactor
        shape.lineCap = .round
        shape.lineJoin = .round
        layer?.addSublayer(shape)
        preview = shape
    }

    fileprivate func selectInlineText(at location: CGPoint) {
        let point = convert(location, from: nil)
        guard let page = page(for: point, nearest: false), let index = document?.index(for: page) else {
            finishInlineEdit()
            return
        }
        let pagePoint = convert(point, to: page)
        finishInlineEdit()
        // Applying the previous edit can replace the PDFDocument and its page objects.
        if let current = document?.page(at: index) { beginInlineEdit(on: current, at: pagePoint) }
    }

    private func beginInlineEdit(on page: PDFPage, at point: CGPoint) {
        guard let window else { return }
        let annotation = page.annotations.reversed().first {
            $0.bounds.contains(point) && ($0.isTextBoxWidget || $0.isFreeTextBox)
        }
        let line: PDFTextLine
        if let annotation {
            guard let document, annotation.canEditBox(in: document) else { return }
            var attributes: [NSAttributedString.Key: Any] = [:]
            if let font = annotation.font { attributes[.font] = font }
            line = PDFTextLine(bounds: annotation.bounds, text: annotation.boxText ?? "", attributes: attributes)
        } else {
            if cachedPage !== page {
                cachedPage = page
                cachedLines = PageText.lines(on: page)
            }
            guard let hit = PageText.line(at: point, in: cachedLines, scale: scaleFactor),
                  !page.annotations.contains(where: { $0.type?.contains("Widget") == true && $0.bounds.intersects(hit.bounds) }) else { return }
            line = hit
        }
        let field = NSTextField(string: line.text)
        field.alignment = PDFTextDirection.isRightToLeft(line.text) ? .right : .natural
        field.isEditable = true
        field.isSelectable = true
        field.isEnabled = true
        field.cell?.isScrollable = true
        field.focusRingType = .none
        field.delegate = self
        field.setAccessibilityLabel("Edit PDF text on page")
        field.toolTip = "Return to apply. Escape to cancel."
        inlineEdit = (page, line, annotation, field)
        textLayer.addSubview(field)
        positionInlineEditInLayer()
        if window.makeFirstResponder(field) {
            if let editor = field.currentEditor() {
                editor.baseWritingDirection = PDFTextDirection.isRightToLeft(line.text) ? .rightToLeft : .natural
                editor.selectedRange = NSRange(location: 0, length: (line.text as NSString).length)
            }
        } else {
            discardInlineEdit()
        }
    }

    func positionInlineEditInLayer() {
        guard let edit = inlineEdit, let host = edit.field.superview else { return }
        let rect = host.convert(convert(edit.line.bounds, from: edit.page), from: self)
        let rotated = edit.page.rotation % 180 != 0
        let height = max(20, (rotated ? rect.width : rect.height) + 6)
        let width = max(125, (rotated ? rect.height : rect.width) + 10)
        let extraWidth = (width - (rotated ? rect.height : rect.width)) / 2
        let angle = CGFloat(-edit.page.rotation)
        let offset: CGPoint
        switch edit.page.rotation {
        case 90: offset = CGPoint(x: 0, y: host.isFlipped ? extraWidth : -extraWidth)
        case 180: offset = CGPoint(x: -extraWidth, y: 0)
        case 270: offset = CGPoint(x: 0, y: host.isFlipped ? -extraWidth : extraWidth)
        default: offset = CGPoint(x: extraWidth, y: 0)
        }
        edit.field.frameCenterRotation = 0
        edit.field.frame = NSRect(x: rect.midX - width / 2 + offset.x, y: rect.midY - height / 2 + offset.y,
                                  width: width, height: height)
        edit.field.frameCenterRotation = angle
        let size = (edit.line.attributes[.font] as? NSFont)?.pointSize ?? edit.line.bounds.height * 0.82
        edit.field.font = .systemFont(ofSize: max(11, size * scaleFactor))
    }

    func finishInlineEdit() {
        guard let edit = inlineEdit else { return }
        let value = edit.field.currentEditor()?.string ?? edit.field.stringValue
        let text = value.components(separatedBy: .newlines).joined(separator: " ")
        discardInlineEdit()
        guard value != edit.line.text else { return }
        if let annotation = edit.annotation {
            onBoxEdit?(edit.page, annotation, value)
        } else {
            onTextEdit?(edit.page, edit.line, text)
        }
    }

    func discardInlineEdit() {
        guard let field = inlineEdit?.field else { return }
        inlineEdit = nil
        field.delegate = nil
        field.abortEditing()
        field.removeFromSuperview()
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field === inlineEdit?.field,
              let editor = field.currentEditor() else { return }
        let rtl = PDFTextDirection.isRightToLeft(editor.string)
        let direction: NSWritingDirection = rtl ? .rightToLeft : .natural
        if editor.baseWritingDirection != direction {
            editor.baseWritingDirection = direction
            editor.alignment = rtl ? .right : .natural
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if notification.object as? NSTextField === inlineEdit?.field { finishInlineEdit() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.cancelOperation(_:)): discardInlineEdit()
        case #selector(NSResponder.insertNewline(_:)): finishInlineEdit()
        default: return false
        }
        return true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let page = strokePage, let first = strokePoints.first else {
            if tool == .pointer { super.mouseDragged(with: event) }
            return
        }
        let point = convert(convert(event.locationInWindow, from: nil), to: page)
        let pageBounds = page.bounds(for: displayBox)
        let position = CGPoint(
            x: min(max(point.x, pageBounds.minX), pageBounds.maxX),
            y: min(max(point.y, pageBounds.minY), pageBounds.maxY)
        )
        guard strokePoints.last != position else { return }
        strokePoints.append(position)
        let path = CGMutablePath()
        path.move(to: convert(first, from: page))
        path.addLines(between: strokePoints.map { convert($0, from: page) })
        preview?.path = path
    }

    override func mouseUp(with event: NSEvent) {
        guard let page = strokePage else {
            if tool == .pointer { super.mouseUp(with: event) }
            return
        }
        mouseDragged(with: event)
        let points = strokePoints
        strokePage = nil
        strokePoints.removeAll(keepingCapacity: true)
        preview?.removeFromSuperlayer()
        preview = nil
        if points.count > 1 { onStroke?(page, points) }
    }
}

extension PDFAnnotation {
    var isTextBoxWidget: Bool { type == "Widget" && widgetFieldType == .text }
    var isFreeTextBox: Bool { type == "FreeText" }
    var boxText: String? { isTextBoxWidget ? widgetStringValue : contents }

    func canEditBox(in document: PDFDocument) -> Bool {
        if isTextBoxWidget {
            return document.allowsFormFieldEntry && !isReadOnly && !isPasswordField
        }
        return isFreeTextBox && document.allowsCommenting
    }
}

final class InlineTextLayer: NSView {
    private weak var pdfView: MarkupView?

    init(pdfView: MarkupView) {
        self.pdfView = pdfView
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("InlineTextLayer uses code-based layout") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let target = super.hitTest(point) else { return nil }
        if target === self, pdfView?.hitTest(point) is NSScroller { return nil }
        return target
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() { addCursorRect(visibleRect, cursor: .iBeam) }

    override func mouseDown(with event: NSEvent) {
        pdfView?.selectInlineText(at: event.locationInWindow)
    }

    override func scrollWheel(with event: NSEvent) {
        pdfView?.scrollWheel(with: event)
    }

    override func layout() {
        super.layout()
        pdfView?.positionInlineEditInLayer()
    }
}
