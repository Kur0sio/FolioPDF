import AppKit
import PDFKit

final class ReaderController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, PDFDocumentDelegate {
    private unowned let document: FolioDocument
    private let pdfView = MarkupView()
    private let sidebar = NSStackView()
    private let search = NSSearchField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let section = NSTextField(labelWithString: "Pages")
    private let clearSearch = NSButton(title: "Clear", target: nil, action: nil)
    private let pageField = NSTextField()
    private let pageCount = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let zoom = NSTextField(labelWithString: "")
    private let tools = NSSegmentedControl(
        labels: MarkupTool.allCases.map(\.rawValue), trackingMode: .selectOne, target: nil, action: nil
    )
    private var thumbnails: [Int: NSImage] = [:]
    private var matches: [PDFSelection] = []
    private var searchActive = false
    private var searchRunning = false
    private var highlightButton: NSButton?
    private var observingDocument: PDFDocument?
    private var pageChangeZoom: (fit: Bool, scale: CGFloat)?
    private var saveButton: NSButton?

    init(document: FolioDocument) {
        self.document = document
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("ReaderController uses code-based layout") }

    override func loadView() {
        let root = NSView()
        view = root
        let toolbar = makeToolbar()
        let footer = makeFooter()
        configureSidebar()
        pdfView.displayMode = .singlePageContinuous
        pdfView.backgroundColor = .windowBackgroundColor
        pdfView.pageShadowsEnabled = true
        pdfView.minScaleFactor = 0.05
        pdfView.maxScaleFactor = 8
        pdfView.canMarkAnswers = { [weak self] in self?.document.canAnnotate == true }
        pdfView.onAnswerClick = { [weak self] page, bounds in self?.document.toggleAnswer(on: page, in: bounds) }
        pdfView.enableAnswerClicks()
        pdfView.onPoint = { [weak self] tool, page, point in self?.placeMarkup(tool, on: page, at: point) }
        pdfView.onTextEdit = { [weak self] page, line, text in
            guard let self else { return }
            do {
                try self.document.replaceText(on: page, in: line.bounds, with: text, attributes: line.attributes)
            } catch { self.presentError(error) }
        }
        pdfView.onBoxEdit = { [weak self] page, annotation, text in
            self?.document.editTextBox(annotation, on: page, text: text)
        }
        pdfView.onStroke = { [weak self] page, points in self?.addInk(on: page, points: points) }
        let canvas = NSView()
        pdfView.translatesAutoresizingMaskIntoConstraints = false
        canvas.addSubview(pdfView)
        NSLayoutConstraint.activate([
            pdfView.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            pdfView.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            pdfView.topAnchor.constraint(equalTo: canvas.topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: canvas.bottomAnchor)
        ])
        pdfView.addLiveMarkup(to: canvas)
        pdfView.addTextLayer(to: canvas)
        let body = NSStackView(views: [sidebar, canvas])
        body.spacing = 0
        body.orientation = .horizontal
        sidebar.widthAnchor.constraint(equalToConstant: 212).isActive = true
        sidebar.setHuggingPriority(.required, for: .horizontal)
        canvas.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let content = NSStackView(views: [toolbar, separator(), body, separator(), footer])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 0
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.topAnchor.constraint(equalTo: root.topAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        for row in content.arrangedSubviews {
            row.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
        let notifications = NotificationCenter.default
        notifications.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: pdfView)
        notifications.addObserver(self, selector: #selector(scaleChanged), name: .PDFViewScaleChanged, object: pdfView)
        notifications.addObserver(self, selector: #selector(selectionChanged), name: .PDFViewSelectionChanged, object: pdfView)
        reloadPDF()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    private func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    private func makeToolbar() -> NSView {
        let open = iconButton("folder", "Open PDF", #selector(openPDF))
        let save = iconButton("square.and.arrow.down", "Save PDF", #selector(savePDF))
        saveButton = save
        let sidebarButton = iconButton("sidebar.left", "Show or Hide Sidebar", #selector(toggleSidebar))
        let highlight = iconButton("highlighter", "Highlight Selected Text", #selector(highlightSelection))
        highlightButton = highlight

        tools.target = self
        tools.action = #selector(toolChanged)
        tools.selectedSegment = 0
        tools.segmentStyle = .rounded
        for (index, tool) in MarkupTool.allCases.enumerated() {
            tools.setToolTip(tool.hint, forSegment: index)
        }

        let zoomOut = iconButton("minus.magnifyingglass", "Zoom Out", #selector(zoomOut))
        let zoomIn = iconButton("plus.magnifyingglass", "Zoom In", #selector(zoomIn))
        let fit = iconButton("arrow.up.left.and.arrow.down.right", "Fit to Window", #selector(fitPage))
        let pages = iconButton("ellipsis.circle", "Page Actions", #selector(showPageActions))
        zoom.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        zoom.alignment = .center
        zoom.widthAnchor.constraint(equalToConstant: 45).isActive = true

        let row = rowStack([open, save, sidebarButton, NSView(), highlight, tools, pages, NSView(), zoomOut, zoom, zoomIn, fit])
        row.edgeInsets = NSEdgeInsets(top: 9, left: 12, bottom: 9, right: 12)
        return row
    }

    private func makeFooter() -> NSView {
        pageField.alignment = .right
        pageField.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        pageField.widthAnchor.constraint(equalToConstant: 45).isActive = true
        pageField.toolTip = "Enter a page number and press Return"
        pageField.setAccessibilityLabel("Current page")
        pageField.target = self
        pageField.action = #selector(goToPage)
        pageCount.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        pageCount.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let previous = iconButton("chevron.left", "Previous Page", #selector(previousPage))
        let next = iconButton("chevron.right", "Next Page", #selector(nextPage))
        let row = rowStack([previous, pageField, pageCount, next, NSView(), status])
        row.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 14)
        return row
    }

    private func configureSidebar() {
        sidebar.orientation = .vertical
        sidebar.alignment = .leading
        sidebar.spacing = 8
        sidebar.edgeInsets = NSEdgeInsets(top: 14, left: 12, bottom: 10, right: 12)
        search.placeholderString = "Search PDF"
        search.sendsWholeSearchString = true
        search.target = self
        search.action = #selector(runSearch)
        section.font = .systemFont(ofSize: 12, weight: .semibold)
        clearSearch.bezelStyle = .inline
        clearSearch.target = self
        clearSearch.action = #selector(clearSearchResults)
        clearSearch.isHidden = true
        let heading = rowStack([section, NSView(), clearSearch])
        heading.heightAnchor.constraint(equalToConstant: 21).isActive = true

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Page"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.rowHeight = 120
        table.intercellSpacing = NSSize(width: 0, height: 4)
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .regular
        table.setAccessibilityLabel("PDF pages and search results")
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        for item in [search, heading, scroll] {
            sidebar.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: sidebar.widthAnchor, constant: -24).isActive = true
        }
    }

    private func rowStack(_ items: [NSView]) -> NSStackView {
        let row = NSStackView(views: items)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        return row
    }

    private func iconButton(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.bezelStyle = .texturedRounded
        button.controlSize = .regular
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.widthAnchor.constraint(equalToConstant: 32).isActive = true
        return button
    }

    func reloadPDF(showing index: Int = 0) {
        guard isViewLoaded else { return }
        let tool = pdfView.tool
        let oldScale = pdfView.scaleFactor
        let fit = pdfView.autoScales
        let hasDocument = pdfView.document != nil
        let anchor = pdfView.currentDestination
        let anchorIndex = anchor?.page.flatMap { pdfView.document?.index(for: $0) }
        pdfView.discardInlineEdit()
        observingDocument?.delegate = nil
        observingDocument?.cancelFindString()
        observingDocument = document.pdf
        document.pdf.delegate = self
        pdfView.showDocument(document.pdf)
        pdfView.autoScales = !hasDocument || fit
        if hasDocument && !fit { pdfView.scaleFactor = oldScale }
        for (index, tool) in MarkupTool.allCases.enumerated() {
            let enabled = tool == .pointer || (tool == .replace ? canEditDocumentText : document.canAnnotate)
            tools.setEnabled(enabled, forSegment: index)
        }
        saveButton?.isEnabled = document.canSave
        setTool(tool == .replace && canEditDocumentText ? .replace : .pointer)
        pagesChanged(showing: document.pdf.page(at: index), resetView: false)
        if let anchor, anchorIndex == index, let page = document.pdf.page(at: index) {
            pdfView.go(to: PDFDestination(page: page, at: anchor.point))
        }
        selectionChanged()
    }

    func annotationsChanged(on pages: [PDFPage]) {
        for page in pages {
            thumbnails.removeValue(forKey: document.pdf.index(for: page))
        }
        pdfView.invalidateMarkup(on: pages)
        table.reloadData()
        syncSidebar()
    }

    var hasLiveMarkup: Bool { pdfView.hasLiveMarkup }

    func withNativeMarkup<T>(on page: PDFPage? = nil, _ body: () -> T) -> T {
        pdfView.withNativeMarkup(on: page, body)
    }

    func prepareForPageChange() {
        searchRunning = false
        document.pdf.cancelFindString()
        pageChangeZoom = (pdfView.autoScales, pdfView.scaleFactor)
        pdfView.showDocument(nil)
    }

    func pagesChanged(showing page: PDFPage?, resetView: Bool = true) {
        clearSearchResults()
        thumbnails.removeAll()
        if resetView {
            if pageChangeZoom == nil { prepareForPageChange() }
            let zoom = pageChangeZoom
            pageChangeZoom = nil
            pdfView.showDocument(document.pdf)
            if let zoom {
                if zoom.fit { pdfView.autoScales = true } else { pdfView.scaleFactor = zoom.scale }
            }
        }
        if let page { pdfView.go(to: page) }
        table.reloadData()
        pageChanged()
        scaleChanged()
    }

    var currentPageIndex: Int { pageIndex ?? 0 }

    private var pageIndex: Int? {
        guard let page = pdfView.currentPage else { return nil }
        let index = document.pdf.index(for: page)
        return (0..<document.pdf.pageCount).contains(index) ? index : nil
    }

    @objc private func pageChanged() {
        pageField.stringValue = pageIndex.map { String($0 + 1) } ?? ""
        pageCount.stringValue = "of \(document.pdf.pageCount)"
        syncSidebar()
    }

    private func syncSidebar() {
        guard !searchActive, let index = pageIndex, index < table.numberOfRows, table.selectedRow != index else { return }
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    @objc private func scaleChanged() {
        pdfView.positionInlineEditInLayer()
        zoom.stringValue = "\(Int((pdfView.scaleFactor * 100).rounded()))%"
    }

    @objc private func selectionChanged() {
        highlightButton?.isEnabled = document.canAnnotate && !(pdfView.currentSelection?.string?.isEmpty ?? true)
    }

    @objc private func openPDF() { NSDocumentController.shared.openDocument(nil) }
    @objc private func savePDF() { document.save(nil) }
    @objc func toggleSidebar() { sidebar.isHidden.toggle() }
    @objc func focusSearch() {
        sidebar.isHidden = false
        view.window?.makeFirstResponder(search)
    }

    @objc private func runSearch() {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        resetSearch(clearField: false)
        guard !query.isEmpty else { return }
        searchActive = true
        searchRunning = true
        clearSearch.isHidden = false
        section.stringValue = "Searching…"
        table.rowHeight = 46
        table.reloadData()
        document.pdf.beginFindString(query, withOptions: .caseInsensitive)
    }

    @objc private func clearSearchResults() { resetSearch(clearField: true) }

    private func resetSearch(clearField: Bool) {
        searchActive = false
        searchRunning = false
        document.pdf.cancelFindString()
        matches.removeAll()
        pdfView.highlightedSelections = nil
        if clearField { search.stringValue = "" }
        section.stringValue = "Pages"
        clearSearch.isHidden = true
        table.rowHeight = 120
        table.reloadData()
        syncSidebar()
    }

    func didMatchString(_ instance: PDFSelection) {
        guard searchRunning else { return }
        instance.color = NSColor.systemYellow.withAlphaComponent(0.45)
        matches.append(instance)
    }

    func documentDidEndDocumentFind(_ notification: Notification) {
        guard searchRunning else { return }
        searchRunning = false
        section.stringValue = matches.isEmpty ? "No matches" : "\(matches.count) \(matches.count == 1 ? "match" : "matches")"
        pdfView.highlightedSelections = matches
        table.reloadData()
        if !matches.isEmpty {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        searchActive ? matches.count : document.pdf.pageCount
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if searchActive {
            let match = matches[row]
            let number = match.pages.first.map { document.pdf.index(for: $0) + 1 } ?? 1
            let location = NSTextField(labelWithString: "Page \(number)")
            location.font = .systemFont(ofSize: 11, weight: .semibold)
            let context = match.string ?? ""
            let detail = NSTextField(labelWithString: context.components(separatedBy: .newlines).joined(separator: " "))
            detail.lineBreakMode = .byTruncatingTail
            detail.textColor = .secondaryLabelColor
            return makeCell([location, detail], alignment: .leading)
        }

        guard let page = document.pdf.page(at: row) else { return nil }
        let image = thumbnails[row] ?? pdfView.withNativeMarkup(on: page) {
            page.thumbnail(of: NSSize(width: 134, height: 96), for: .cropBox)
        }
        if thumbnails.count >= 140 { thumbnails.removeAll(keepingCapacity: true) }
        thumbnails[row] = image
        let preview = NSImageView(image: image)
        preview.imageScaling = .scaleProportionallyUpOrDown
        preview.widthAnchor.constraint(equalToConstant: 134).isActive = true
        preview.heightAnchor.constraint(equalToConstant: 94).isActive = true
        let label = NSTextField(labelWithString: "Page \(row + 1)")
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        return makeCell([preview, label], alignment: .centerX)
    }

    private func makeCell(_ items: [NSView], alignment: NSLayoutConstraint.Attribute) -> NSView {
        let cell = NSTableCellView()
        let content = NSStackView(views: items)
        content.orientation = .vertical
        content.alignment = alignment
        content.spacing = 2
        content.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(content)
        NSLayoutConstraint.activate([
            content.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            content.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            content.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8)
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0 else { return }
        if searchActive {
            guard matches.indices.contains(row) else { return }
            pdfView.setCurrentSelection(matches[row], animate: false)
            pdfView.go(to: matches[row])
        } else if row != pageIndex, let page = document.pdf.page(at: row) {
            pdfView.go(to: page)
        }
    }

    @objc func nextMatch() { stepMatch(by: 1) }
    @objc func previousMatch() { stepMatch(by: -1) }

    private func stepMatch(by step: Int) {
        guard !matches.isEmpty else { return }
        let row = (max(table.selectedRow, 0) + step + matches.count) % matches.count
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func goToPage() {
        if let number = Int(pageField.stringValue), number > 0, number <= document.pdf.pageCount,
           let page = document.pdf.page(at: number - 1) {
            pdfView.go(to: page)
        } else { NSSound.beep() }
        pageChanged()
        view.window?.makeFirstResponder(pdfView)
    }

    @objc func previousPage() { pdfView.goToPreviousPage(nil) }
    @objc func nextPage() { pdfView.goToNextPage(nil) }
    @objc func zoomIn() { pdfView.zoomIn(nil) }
    @objc func zoomOut() { pdfView.zoomOut(nil) }
    @objc func fitPage() { pdfView.autoScales = true }

    @objc private func toolChanged() {
        guard MarkupTool.allCases.indices.contains(tools.selectedSegment) else { return }
        setTool(MarkupTool.allCases[tools.selectedSegment])
    }

    private func setTool(_ tool: MarkupTool) {
        guard tool == .pointer || (tool == .replace ? canEditDocumentText : document.canAnnotate) else { return }
        if tool != .replace { pdfView.finishInlineEdit() }
        pdfView.tool = tool
        tools.selectedSegment = MarkupTool.allCases.firstIndex(of: tool) ?? 0
        status.stringValue = document.canSave ? tool.hint : "Read-only PDF"
        if tool != .pointer { pdfView.clearSelection() }
    }

    @objc func highlightSelection() {
        guard document.canAnnotate, let selection = pdfView.currentSelection else { return }
        let annotations = selection.selectionsByLine().flatMap { line in
            line.pages.compactMap { page -> (PDFPage, PDFAnnotation)? in
                let bounds = line.bounds(for: page)
                guard !bounds.isEmpty else { return nil }
                let annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
                annotation.color = NSColor(calibratedRed: 1, green: 0.80, blue: 0.14, alpha: 0.6)
                let corners = [
                    CGPoint(x: 0, y: bounds.height), CGPoint(x: bounds.width, y: bounds.height),
                    .zero, CGPoint(x: bounds.width, y: 0)
                ]
                annotation.quadrilateralPoints = corners.map { NSValue(point: $0) }
                return (page, annotation)
            }
        }
        document.addAnnotations(annotations, name: "Highlight Text")
        pdfView.clearSelection()
    }

    private func placeMarkup(_ tool: MarkupTool, on page: PDFPage, at point: CGPoint) {
        if tool == .eraser {
            let slash = CharacterSet(charactersIn: "/")
            let removable = [PDFAnnotationSubtype.highlight, .text, .freeText, .ink]
                .map { $0.rawValue.trimmingCharacters(in: slash) }
            if let annotation = page.annotations.reversed().first(where: {
                guard let type = $0.type, $0.bounds.contains(point) else { return false }
                return removable.contains(type.trimmingCharacters(in: slash))
            }) {
                document.removeAnnotation(annotation, from: page)
            }
            return
        }
        guard tool == .note || tool == .text, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = tool == .note ? "Add Note" : "Add Text"
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        input.placeholderString = tool == .note ? "Note" : "Text to place on the page"
        alert.accessoryView = input
        alert.window.initialFirstResponder = input
        alert.beginSheetModal(for: window) { [weak self] response in
            let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard response == .alertFirstButtonReturn, !text.isEmpty else { return }
            self?.addText(text, tool: tool, on: page, at: point)
        }
    }

    var canEditDocumentText: Bool { document.canReplaceText || document.canEditBoxes }

    @objc func editDocumentText() {
        setTool(pdfView.tool == .replace ? .pointer : .replace)
    }

    func finishTextEdit() { pdfView.finishInlineEdit() }

    private func addText(_ text: String, tool: MarkupTool, on page: PDFPage, at point: CGPoint) {
        let pageBounds = page.bounds(for: pdfView.displayBox)
        let font = NSFont.systemFont(ofSize: 14)
        let isNote = tool == .note
        let measured = (text as NSString).size(withAttributes: [.font: font]).width
        let width = min(pageBounds.width, isNote ? 24 : max(70, min(280, ceil(measured) + 16)))
        let measuredHeight = (text as NSString).boundingRect(
            with: NSSize(width: max(1, width - 12), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        ).height
        let height = min(pageBounds.height, isNote ? 24 : max(26, ceil(measuredHeight) + 14))
        let bounds = NSRect(
            x: min(max(point.x, pageBounds.minX), pageBounds.maxX - width),
            y: min(max(point.y - height, pageBounds.minY), pageBounds.maxY - height),
            width: width, height: height
        )
        let annotation = PDFAnnotation(bounds: bounds, forType: isNote ? .text : .freeText, withProperties: nil)
        annotation.contents = text
        if isNote {
            annotation.iconType = .comment
            annotation.color = NSColor(calibratedRed: 1, green: 0.76, blue: 0.17, alpha: 1)
        } else {
            annotation.font = font
            annotation.fontColor = .black
            annotation.color = .clear
            let border = PDFBorder()
            border.lineWidth = 0
            annotation.border = border
        }
        document.addAnnotations([(page, annotation)], name: isNote ? "Add Note" : "Add Text")
    }

    private func addInk(on page: PDFPage, points: [CGPoint]) {
        guard let first = points.first else { return }
        let bounds = points.reduce(CGRect(origin: first, size: CGSize(width: 1, height: 1))) {
            $0.union(CGRect(origin: $1, size: CGSize(width: 1, height: 1)))
        }.insetBy(dx: -4, dy: -4)
        let path = NSBezierPath()
        path.move(to: CGPoint(x: first.x - bounds.minX, y: first.y - bounds.minY))
        for point in points.dropFirst() {
            path.line(to: CGPoint(x: point.x - bounds.minX, y: point.y - bounds.minY))
        }
        let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        annotation.color = MarkupView.inkColor
        let border = PDFBorder()
        border.lineWidth = MarkupView.inkWidth
        annotation.border = border
        annotation.add(path)
        document.addAnnotations([(page, annotation)], name: "Draw Stroke")
    }

    @objc private func showPageActions(_ sender: NSButton) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let index = pageIndex ?? 0
        let canEdit = document.canAssemble
        let hasNext = index + 1 < document.pdf.pageCount
        let actions: [(String, Selector, Bool)] = [
            ("Rotate Left", #selector(rotateLeft), canEdit),
            ("Rotate Right", #selector(rotateRight), canEdit),
            ("Move Page Earlier", #selector(moveEarlier), canEdit && index > 0),
            ("Move Page Later", #selector(moveLater), canEdit && hasNext),
            ("Insert PDF After Page…", #selector(insertPDF), canEdit),
            ("Delete Current Page", #selector(deletePage), canEdit && document.pdf.pageCount > 1)
        ]
        for (title, action, enabled) in actions {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.isEnabled = enabled
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }

    @objc func rotateLeft() {
        if let page = pdfView.currentPage { document.rotate(page, by: -90) }
    }
    @objc func rotateRight() {
        if let page = pdfView.currentPage { document.rotate(page, by: 90) }
    }
    @objc func moveEarlier() {
        if let index = pageIndex { document.movePage(from: index, to: index - 1) }
    }
    @objc func moveLater() {
        if let index = pageIndex { document.movePage(from: index, to: index + 1) }
    }
    @objc func deletePage() {
        if let index = pageIndex { document.deletePage(at: index) }
    }

    @objc func insertPDF() {
        guard document.canAssemble, let window = view.window, let index = pageIndex else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.message = "Choose a PDF to insert after page \(index + 1)."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                try self.document.insertPDF(Data(contentsOf: url), at: index + 1)
            } catch { self.presentError(error) }
        }
    }
}

extension MarkupTool {
    var hint: String {
        switch self {
        case .replace: return "Click text to edit it. Return applies the change. Escape cancels."
        case .pointer: return "Select text or click a printed answer box or circle to mark it."
        case .note: return "Click the page to place a note."
        case .text: return "Click the page to add a text box."
        case .ink: return "Drag on the page to draw."
        case .eraser: return "Click a highlight, note, text box, or drawing to remove it."
        }
    }
}

