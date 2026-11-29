import AppKit
import PDFKit
import QuartzCore

enum MarkupTool: String, CaseIterable {
    case pointer = "Select"
    case note = "Note"
    case text = "Text"
    case ink = "Pen"
    case eraser = "Erase"
}

final class MarkupView: PDFView {
    static let inkColor = NSColor(calibratedRed: 0.11, green: 0.31, blue: 0.74, alpha: 1)
    static let inkWidth: CGFloat = 2.5

    var tool: MarkupTool = .pointer {
        didSet { window?.invalidateCursorRects(for: self) }
    }
    var onPoint: ((MarkupTool, PDFPage, CGPoint) -> Void)?
    var onStroke: ((PDFPage, [CGPoint]) -> Void)?
    private var strokePage: PDFPage?
    private var strokePoints: [CGPoint] = []
    private var preview: CAShapeLayer?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let target = super.hitTest(point)
        guard target != nil, tool != .pointer,
              page(for: convert(point, from: superview), nearest: false) != nil else { return target }
        // PDFKit's page subviews handle selection in pointer mode.
        return self
    }

    override func resetCursorRects() {
        if tool == .pointer { super.resetCursorRects() }
        else { addCursorRect(visibleRect, cursor: tool == .text ? .iBeam : .crosshair) }
    }

    override func scrollWheel(with event: NSEvent) {
        if tool != .pointer, let scroll = documentView?.enclosingScrollView {
            scroll.scrollWheel(with: event)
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
