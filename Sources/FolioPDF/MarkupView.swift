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

final class MarkupView: PDFView, NSTextFieldDelegate, NSGestureRecognizerDelegate {
    static let inkColor = NSColor(calibratedRed: 0.11, green: 0.31, blue: 0.74, alpha: 1)
    static let inkWidth: CGFloat = 2.5

    var tool: MarkupTool = .pointer {
        didSet {
            textLayer.isHidden = tool != .replace
            window?.invalidateCursorRects(for: self)
        }
    }
    fileprivate lazy var textLayer = InlineTextLayer(pdfView: self)

    private lazy var liveMarkup = LiveMarkupView(pdfView: self)
    private weak var observedClip: NSClipView?
    private var annotationsDrawnLive: [PDFPage: [PDFAnnotation]] = [:]

    func addLiveMarkup(to container: NSView) {
        liveMarkup.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(liveMarkup, positioned: .above, relativeTo: self)
        NSLayoutConstraint.activate([
            liveMarkup.leadingAnchor.constraint(equalTo: leadingAnchor),
            liveMarkup.trailingAnchor.constraint(equalTo: trailingAnchor),
            liveMarkup.topAnchor.constraint(equalTo: topAnchor),
            liveMarkup.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        for name in [Notification.Name.PDFViewVisiblePagesChanged, .PDFViewScaleChanged, .PDFViewDisplayBoxChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshLiveMarkup), name: name, object: self)
        }
    }

    func addTextLayer(to container: NSView) {
        textLayer.isHidden = tool != .replace
        textLayer.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(textLayer, positioned: .above, relativeTo: liveMarkup.superview === container ? liveMarkup : self)
        NSLayoutConstraint.activate([
            textLayer.leadingAnchor.constraint(equalTo: leadingAnchor),
            textLayer.trailingAnchor.constraint(equalTo: trailingAnchor),
            textLayer.topAnchor.constraint(equalTo: topAnchor),
            textLayer.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    override func layout() {
        super.layout()
        let clip = documentView?.enclosingScrollView?.contentView
        if observedClip !== clip {
            if let observedClip {
                NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: observedClip)
            }
            observedClip = clip
            if let clip {
                clip.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(refreshLiveMarkup),
                                                       name: NSView.boundsDidChangeNotification, object: clip)
            }
        }
        refreshLiveMarkup()
    }

    func showDocument(_ document: PDFDocument?) {
        restoreNativeMarkup()
        self.document = document
        refreshLiveMarkup()
    }

    func invalidateMarkup(on pages: [PDFPage]) {
        refreshLiveMarkup()
        for page in pages { annotationsChanged(on: page) }
    }

    @objc private func refreshLiveMarkup() {
        guard liveMarkup.superview != nil else { return }
        let previous = annotationsDrawnLive
        let suppressed = Set(previous.values.joined())
        var current: [PDFPage: [PDFAnnotation]] = [:]
        for page in visiblePages {
            let annotations = page.annotations.filter { annotation in
                guard annotation.type == "Ink" || annotation.isFreeTextBox else { return false }
                let flags = annotation.value(forAnnotationKey: .flags) as? Int ?? 0
                return flags & 0x18 == 0 && (annotation.shouldDisplay || suppressed.contains(annotation))
            }
            if !annotations.isEmpty { current[page] = annotations }
        }
        let visible = Set(current.values.joined())
        annotationsDrawnLive = current
        for annotation in suppressed.subtracting(visible) { annotation.shouldDisplay = true }
        for annotation in visible.subtracting(suppressed) { annotation.shouldDisplay = false }
        liveMarkup.needsDisplay = true
    }

    private func restoreNativeMarkup() {
        for annotation in annotationsDrawnLive.values.joined() { annotation.shouldDisplay = true }
        annotationsDrawnLive.removeAll()
    }

    func withNativeMarkup<T>(on page: PDFPage? = nil, _ body: () -> T) -> T {
        let annotations = page.map { annotationsDrawnLive[$0] ?? [] } ?? Array(annotationsDrawnLive.values.joined())
        // Save and print the original display flags while the viewer draws its own layer.
        let hidden = annotations.filter { !$0.shouldDisplay }
        for annotation in hidden { annotation.shouldDisplay = true }
        defer { for annotation in hidden { annotation.shouldDisplay = false } }
        return body()
    }

    var hasLiveMarkup: Bool { !annotationsDrawnLive.isEmpty }

    deinit {
        for annotation in annotationsDrawnLive.values.joined() { annotation.shouldDisplay = true }
        NotificationCenter.default.removeObserver(self)
    }

    fileprivate func drawLiveMarkup(in overlay: NSView, dirtyRect: CGRect, context: CGContext) {
        for (page, annotations) in annotationsDrawnLive {
            let box = page.bounds(for: displayBox)
            let frame = overlay.convert(convert(box, from: page), from: self)
            let clip = frame.intersection(dirtyRect)
            guard !clip.isEmpty, !box.isEmpty else { continue }
            let rotatesAxes = page.rotation % 180 != 0
            let pageWidth = rotatesAxes ? box.height : box.width
            let pageHeight = rotatesAxes ? box.width : box.height
            context.saveGState()
            context.clip(to: clip)
            // PDFKit draws the annotation in rotated coordinates relative to the box.
            context.translateBy(x: frame.minX, y: frame.minY)
            context.scaleBy(x: frame.width / pageWidth, y: frame.height / pageHeight)
            for annotation in annotations { annotation.draw(with: displayBox, in: context) }
            context.restoreGState()
        }
    }

    var canMarkAnswers: (() -> Bool)?
    var onAnswerClick: ((PDFPage, CGRect) -> Void)?
    private var answerHit: (PDFPage, CGRect)?

    func enableAnswerClicks() {
        let recognizer = NSClickGestureRecognizer(target: self, action: #selector(markAnswer))
        recognizer.delegate = self
        recognizer.delaysPrimaryMouseButtonEvents = true
        addGestureRecognizer(recognizer)
    }

    func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
        answerHit = nil
        guard tool == .pointer, canMarkAnswers?() == true,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return false }
        let point = convert(event.locationInWindow, from: nil)
        guard visibleRect.contains(point), let page = page(for: point, nearest: false) else { return false }
        let pagePoint = convert(point, to: page)
        let tolerance = min(2, 3 / scaleFactor)
        guard !page.annotations.contains(where: {
            ($0.type == "Widget" || $0.type == "Link") && $0.bounds.contains(pagePoint)
        }), let bounds = PrintedAnswer.bounds(at: pagePoint, on: page, tolerance: tolerance) else { return false }
        answerHit = (page, bounds)
        return true
    }

    @objc private func markAnswer() {
        guard let (page, bounds) = answerHit else { return }
        answerHit = nil
        onAnswerClick?(page, bounds)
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

private final class LiveMarkupView: NSView {
    private weak var pdfView: MarkupView?

    init(pdfView: MarkupView) {
        self.pdfView = pdfView
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("LiveMarkupView uses code-based layout") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        pdfView?.drawLiveMarkup(in: self, dirtyRect: dirtyRect, context: context)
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

enum PrintedAnswer {
    private static let markName = "FolioPDF Answer Checkmark"
    private static let symbols: Set<UInt16> = [0x25A1, 0x25AB, 0x25CB, 0x25EF, 0x2610, 0x2B1C, 0x2B55]

    static func isMark(_ annotation: PDFAnnotation) -> Bool {
        annotation.type == "Ink" && annotation.contents == markName
    }

    static func bounds(at point: CGPoint, on page: PDFPage, tolerance: CGFloat) -> CGRect? {
        if let mark = page.annotations.first(where: {
            isMark($0) && $0.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        }) {
            return mark.bounds
        }

        // PDFKit's selection bounds follow the extracted string order, which can differ
        // from the drawing order used by characterBounds(at:).
        let text = (page.string ?? "") as NSString
        var nearest: CGRect?
        var distance = CGFloat.infinity
        for index in 0..<min(text.length, page.numberOfCharacters) where symbols.contains(text.character(at: index)) {
            guard let selection = page.selection(for: NSRange(location: index, length: 1)) else { continue }
            let bounds = selection.bounds(for: page)
            guard !bounds.isEmpty, bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { continue }
            let offset = hypot(bounds.midX - point.x, bounds.midY - point.y)
            if offset < distance {
                distance = offset
                nearest = bounds
            }
        }
        return outline(at: point, on: page, tolerance: tolerance, rejectText: nearest == nil) ?? nearest
    }

    static func mark(in bounds: CGRect) -> PDFAnnotation {
        let width = bounds.width
        let height = min(bounds.height, width * 1.15)
        let bottom = (bounds.height - height) / 2
        let path = NSBezierPath()
        path.move(to: CGPoint(x: width * 0.18, y: bottom + height * 0.48))
        path.line(to: CGPoint(x: width * 0.43, y: bottom + height * 0.22))
        path.line(to: CGPoint(x: width * 0.85, y: bottom + height * 0.81))
        let mark = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        mark.contents = markName
        mark.color = MarkupView.inkColor
        let border = PDFBorder()
        border.lineWidth = min(2.6, max(0.8, min(width, height) * 0.17))
        mark.border = border
        mark.add(path)
        return mark
    }
}

private extension PrintedAnswer {
    static func outline(at point: CGPoint, on page: PDFPage, tolerance: CGFloat, rejectText: Bool) -> CGRect? {
        guard let pageRef = page.pageRef else { return nil }
        let pixelsPerPoint: CGFloat = 4
        let side = 192
        let center = side / 2
        let radius = CGFloat(center) / pixelsPerPoint
        let origin = CGPoint(x: point.x - radius, y: point.y - radius)
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.scaleBy(x: pixelsPerPoint, y: pixelsPerPoint)
        context.translateBy(x: -origin.x, y: -origin.y)
        context.drawPDFPage(pageRef)

        // An empty printed outline encloses a light region. Flood-fill that region
        // so nearby text, table rules, and the page background cannot act as targets.
        let pixels = data.bindMemory(to: UInt8.self, capacity: side * side)
        let reach = Int(ceil((tolerance + 1) * pixelsPerPoint))
        var visited = [Bool](repeating: false, count: side * side)
        for y in (center - reach)...(center + reach) {
            for x in (center - reach)...(center + reach) {
                let start = y * side + x
                guard !visited[start], pixels[start] > 175 else { continue }
                var region = [start]
                visited[start] = true
                var head = 0
                var minX = x, maxX = x, minY = y, maxY = y
                while head < region.count {
                    let pixel = region[head]
                    head += 1
                    let column = pixel % side
                    let row = pixel / side
                    minX = min(minX, column)
                    maxX = max(maxX, column)
                    minY = min(minY, row)
                    maxY = max(maxY, row)
                    guard column > 0, column < side - 1, row > 0, row < side - 1 else { continue }
                    for next in [pixel - 1, pixel + 1, pixel - side, pixel + side] {
                        if !visited[next], pixels[next] > 175 {
                            visited[next] = true
                            region.append(next)
                        }
                    }
                }
                let width = maxX - minX + 1
                let height = maxY - minY + 1
                guard minX > 0, minY > 0, maxX < side - 1, maxY < side - 1,
                      (10...100).contains(width), (10...100).contains(height),
                      Double(min(width, height)) / Double(max(width, height)) >= 0.72,
                      Double(region.count) / Double(width * height) >= 0.68 else { continue }
                let bounds = CGRect(x: origin.x + CGFloat(minX) / pixelsPerPoint,
                                    y: origin.y + CGFloat(side - maxY - 1) / pixelsPerPoint,
                                    width: CGFloat(width) / pixelsPerPoint,
                                    height: CGFloat(height) / pixelsPerPoint).insetBy(dx: -0.5, dy: -0.5)
                guard bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { continue }
                if rejectText, let text = page.selection(for: bounds)?.string,
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                return bounds
            }
        }
        return nil
    }
}
