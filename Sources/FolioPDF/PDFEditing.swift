import AppKit
import CoreText
import PDFKit
import Vision

struct PDFEditError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// qpdf jobs receive passwords over stdin. Each job owns its scratch files.
enum PDFJob {
    static func run(_ input: Data, extra: Data, replacement: (index: Int, stamp: Data)? = nil, configure: (String) -> [String: Any]) throws -> Data {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("Folio-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let source = dir.appendingPathComponent("input.pdf")
        let attachment = dir.appendingPathComponent("extra.pdf")
        let output = dir.appendingPathComponent("output.pdf")
        try input.write(to: source)
        try extra.write(to: attachment)
        var job = configure(attachment.path)
        job["inputFile"] = source.path
        job["outputFile"] = output.path
        #if SWIFT_PACKAGE
        let bundle = Bundle.module
        #else
        let bundle = Bundle.main
        #endif
        guard let helper = bundle.url(forResource: "folio-pdf", withExtension: nil, subdirectory: "QPDF") else {
            throw PDFEditError("The bundled PDF editing helper is missing. Rebuild the application.")
        }
        let process = Process()
        process.executableURL = helper
        if let replacement {
            let stamp = dir.appendingPathComponent("replacement.pdf")
            try replacement.stamp.write(to: stamp)
            process.arguments = ["replace-page-painting", String(replacement.index), attachment.path, stamp.path]
        }
        let stdin = Pipe()
        process.standardInput = stdin
        process.standardOutput = FileHandle.nullDevice
        let diagnostics = dir.appendingPathComponent("diagnostics.txt")
        guard fm.createFile(atPath: diagnostics.path, contents: nil) else { throw FolioError.failedToSave }
        let errorOutput = try FileHandle(forWritingTo: diagnostics)
        defer { try? errorOutput.close() }
        process.standardError = errorOutput
        let request = try JSONSerialization.data(withJSONObject: job)
        try process.run()
        do {
            try stdin.fileHandleForWriting.write(contentsOf: request)
            try stdin.fileHandleForWriting.close()
        } catch {
            try? stdin.fileHandleForWriting.close()
            process.waitUntilExit()
            throw error
        }
        process.waitUntilExit()
        let repaired = process.terminationStatus == 3 && recoveredPDFKitStreamLengths(at: diagnostics, input: source)
        guard process.terminationReason == .exit, process.terminationStatus == 0 || repaired else {
            throw PDFEditError("The PDF editing helper could not complete this change without errors. The current document was kept.")
        }
        return try Data(contentsOf: output)
    }
    // PDFKit can omit the stream length for embedded fonts in form appearances.
    // qpdf repairs it. Other warnings still fail the job.
    private static func recoveredPDFKitStreamLengths(at log: URL, input: URL) -> Bool {
        guard let diagnostics = try? String(contentsOf: log, encoding: .utf8) else { return false }
        let warnings = diagnostics.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("qpdf: operation succeeded with warnings;") }
        let missing = warnings.filter { $0.hasSuffix("stream dictionary lacks /Length key") }.count
        let attempts = warnings.filter { $0.hasSuffix("attempting to recover stream length") }.count
        let recovered = warnings.filter { $0.contains(": recovered stream length: ") }.count
        return recovered > 0 && missing == recovered && attempts == recovered && warnings.count == recovered * 3
            && warnings.allSatisfy { $0.hasPrefix("WARNING: " + input.path + " (object ") }
    }

}

struct PDFTextLine {
    let bounds: CGRect
    let text: String
    let attributes: [NSAttributedString.Key: Any]
}

enum PDFTextDirection {
    private static let firstStrong = try! NSRegularExpression(pattern: #"[\p{Bidi_Class=L}\p{Bidi_Class=R}\p{Bidi_Class=AL}]"#)
    private static let rightToLeft = try! NSRegularExpression(pattern: #"[\p{Bidi_Class=R}\p{Bidi_Class=AL}]"#)
    private static let arabicLetter = try! NSRegularExpression(pattern: #"\p{Script=Arabic}"#)

    static func isRightToLeft(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        guard let first = firstStrong.firstMatch(in: text, range: range) else { return false }
        return rightToLeft.firstMatch(in: text, range: first.range) != nil
    }

    static func font(for text: String, preferred: NSFont) -> NSFont {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = arabicLetter.firstMatch(in: text, range: range) else { return preferred }
        let font = CTFontCreateForString(preferred, text as CFString, CFRange(location: match.range.location, length: match.range.length))
        return font as NSFont
    }
}

enum PageText {
    static func line(at point: CGPoint, in lines: [PDFTextLine], scale: CGFloat) -> PDFTextLine? {
        let padding = 3 / max(scale, 0.05)
        return lines.filter { $0.bounds.insetBy(dx: -padding, dy: -padding).contains(point) }
            .min { abs($0.bounds.midY - point.y) < abs($1.bounds.midY - point.y) }
    }

    static func lines(on page: PDFPage) -> [PDFTextLine] {
        let crop = page.bounds(for: .cropBox)
        let lines = (page.selection(for: crop)?.selectionsByLine() ?? []).compactMap { selection -> PDFTextLine? in
            guard let text = selection.attributedString, text.length > 0 else { return nil }
            let line = text.string.trimmingCharacters(in: .newlines)
            let bounds = selection.bounds(for: page).intersection(crop)
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty, !bounds.isEmpty else { return nil }
            return PDFTextLine(bounds: bounds, text: line, attributes: text.attributes(at: 0, effectiveRange: nil))
        }
        return lines.isEmpty ? recognizedLines(on: page, in: crop) : lines
    }

    // OCR is limited to the region the user selected, in unrotated PDF page coordinates.
    static func recognize(on page: PDFPage, in rect: CGRect) -> String {
        recognizedLines(on: page, in: rect).map(\.text).joined(separator: " ")
    }

    private static func recognizedLines(on page: PDFPage, in rect: CGRect) -> [PDFTextLine] {
        guard let ref = page.pageRef, rect.width > 0, rect.height > 0 else { return [] }
        let scale = min(3, 2400 / max(rect.width, rect.height))
        guard let bitmap = CGContext(data: nil, width: max(1, Int(ceil(rect.width * scale))),
              height: max(1, Int(ceil(rect.height * scale))), bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
        bitmap.scaleBy(x: scale, y: scale)
        bitmap.translateBy(x: -rect.minX, y: -rect.minY)
        bitmap.setFillColor(NSColor.white.cgColor)
        bitmap.fill(rect)
        bitmap.drawPDFPage(ref)
        guard let image = bitmap.makeImage() else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        if let supported = try? request.supportedRecognitionLanguages(),
           let arabic = supported.first(where: { $0 == "ar" || $0.hasPrefix("ar-") }) {
            request.recognitionLanguages = ["en-US", arabic].filter { supported.contains($0) }
            request.automaticallyDetectsLanguage = true
        }
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            let box = observation.boundingBox
            let bounds = CGRect(x: rect.minX + box.minX * rect.width, y: rect.minY + box.minY * rect.height,
                                width: box.width * rect.width, height: box.height * rect.height)
            return PDFTextLine(bounds: bounds, text: text, attributes: [:])
        }.sorted { $0.bounds.midY > $1.bounds.midY }
    }

    static func overlay(on page: PDFPage, lines: [PDFTextLine]) throws -> Data {
        var box = page.pageRef?.getBoxRect(.mediaBox) ?? page.bounds(for: .mediaBox)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw FolioError.failedToSave }
        context.beginPDFPage(nil)
        for line in lines {
            let rect = line.bounds
            context.setFillColor(NSColor.white.cgColor)
            context.fill(rect)
            guard !line.text.isEmpty else { continue }
            let preferred = line.attributes[.font] as? NSFont ?? NSFont.systemFont(ofSize: rect.height * 0.82)
            let original = PDFTextDirection.font(for: line.text, preferred: preferred)
            let rtl = PDFTextDirection.isRightToLeft(line.text)
            let paragraph = NSMutableParagraphStyle()
            paragraph.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
            let color = line.attributes[.foregroundColor] as? NSColor ?? NSColor.black
            func makeLine(_ font: NSFont) -> CTLine {
                CTLineCreateWithAttributedString(NSAttributedString(string: line.text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]))
            }
            let length = max(1, CTLineGetTypographicBounds(makeLine(original), nil, nil, nil))
            let scale = min(1, rect.width / length, rect.height / max(1, original.ascender - original.descender))
            let font = NSFontManager.shared.convert(original, toSize: original.pointSize * scale)
            let shaped = makeLine(font)
            let width = CTLineGetTypographicBounds(shaped, nil, nil, nil)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: rtl ? rect.maxX - width : rect.minX,
                                           y: rect.midY - (font.ascender + font.descender) / 2)
            CTLineDraw(shaped, context)
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}
