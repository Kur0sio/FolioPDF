import AppKit

final class FolioApp: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var welcome: NSWindow?
    private var recentButton: NSButton?

    func applicationWillFinishLaunching(_ notification: Notification) {
        makeMenus()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }


    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showWelcome() }
        return true
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        showWelcome()
        return true
    }

    @objc func showWelcome() {
        if welcome == nil { welcome = makeWelcome() }
        recentButton?.isEnabled = !NSDocumentController.shared.recentDocumentURLs.isEmpty
        welcome?.makeKeyAndOrderFront(nil)
    }

    @objc private func openPDF() {
        NSDocumentController.shared.openDocument(nil)
    }

    @objc private func openRecent(_ sender: NSButton) {
        let menu = NSMenu()
        for url in NSDocumentController.shared.recentDocumentURLs.prefix(12) {
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecentItem), keyEquivalent: "")
            item.representedObject = url
            item.target = self
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
    }

    @objc private func openRecentItem(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }

    private func makeWelcome() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 470, height: 335),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: false
        )
        window.title = "Folio PDF"
        window.isReleasedWhenClosed = false
        window.center()
        let iconImage = NSImage(systemSymbolName: "doc.richtext", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 64, weight: .light))
        let icon = NSImageView(image: iconImage ?? NSImage())
        icon.contentTintColor = .controlAccentColor

        let title = NSTextField(labelWithString: "Folio PDF")
        title.font = .systemFont(ofSize: 38, weight: .semibold)
        let subtitle = NSTextField(labelWithString: "Read, mark up, and organize your PDFs.")
        subtitle.font = .systemFont(ofSize: 14)
        subtitle.textColor = .secondaryLabelColor

        let open = NSButton(title: "Open PDF…", target: self, action: #selector(openPDF))
        open.bezelStyle = .rounded
        open.controlSize = .large
        open.keyEquivalent = "\r"
        let recent = NSButton(title: "Recent PDFs", target: self, action: #selector(openRecent))
        recent.bezelStyle = .rounded
        recent.controlSize = .large
        recentButton = recent
        let controls = NSStackView(views: [open, recent])
        controls.spacing = 10

        let content = NSStackView(views: [icon, title, subtitle, controls])
        content.orientation = .vertical
        content.alignment = .centerX
        content.spacing = 8
        content.setCustomSpacing(18, after: icon)
        content.setCustomSpacing(26, after: subtitle)
        content.translatesAutoresizingMaskIntoConstraints = false
        guard let root = window.contentView else { return window }
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: root.centerYAnchor, constant: -7)
        ])
        return window
    }

    private var currentReader: ReaderController? {
        (NSDocumentController.shared.currentDocument as? FolioDocument)?.reader
    }

    @objc private func performReaderAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? String, let reader = currentReader else { return }
        _ = reader.perform(NSSelectorFromString(action))
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(performReaderAction) {
            if menuItem.representedObject as? String == NSStringFromSelector(#selector(ReaderController.editDocumentText)) {
                return currentReader?.canEditDocumentText == true
            }
            return currentReader != nil
        }
        return true
    }

    private func makeMenus() {
        let main = NSMenu()
        NSApp.mainMenu = main

        func addMenu(_ title: String) -> NSMenu {
            let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            root.submenu = menu
            main.addItem(root)
            return menu
        }

        @discardableResult
        func item(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "",
                  _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            menu.addItem(item)
            return item
        }

        func readerItem(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "",
                        _ modifiers: NSEvent.ModifierFlags = .command) {
            let entry = item(menu, title, #selector(performReaderAction), key, modifiers, target: self)
            entry.representedObject = NSStringFromSelector(action)
        }

        let app = addMenu("Folio PDF")
        item(app, "About Folio PDF", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: NSApp)
        app.addItem(.separator())
        item(app, "Hide Folio PDF", #selector(NSApplication.hide(_:)), "h", target: NSApp)
        item(app, "Quit Folio PDF", #selector(NSApplication.terminate(_:)), "q", target: NSApp)

        let file = addMenu("File")
        item(file, "Open…", #selector(openPDF), "o", target: self)
        file.addItem(.separator())
        item(file, "Close Window", #selector(NSWindow.performClose(_:)), "w")
        item(file, "Save", #selector(NSDocument.save(_:)), "s")
        item(file, "Save As…", #selector(NSDocument.saveAs(_:)), "s", [.command, .shift])
        file.addItem(.separator())
        item(file, "Print…", #selector(NSDocument.printDocument(_:)), "p")

        let edit = addMenu("Edit")
        item(edit, "Undo", Selector(("undo:")), "z")
        item(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        item(edit, "Cut", #selector(NSText.cut(_:)), "x")
        item(edit, "Copy", #selector(NSText.copy(_:)), "c")
        item(edit, "Paste", #selector(NSText.paste(_:)), "v")
        item(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        readerItem(edit, "Find in PDF", #selector(ReaderController.focusSearch), "f")
        readerItem(edit, "Next Match", #selector(ReaderController.nextMatch), "g")
        readerItem(edit, "Previous Match", #selector(ReaderController.previousMatch), "g", [.command, .shift])
        readerItem(edit, "Edit PDF Text", #selector(ReaderController.editDocumentText))
        readerItem(edit, "Highlight Selected Text", #selector(ReaderController.highlightSelection), "h", [.command, .shift])

        let view = addMenu("View")
        readerItem(view, "Show or Hide Sidebar", #selector(ReaderController.toggleSidebar), "s", [.command, .option])
        readerItem(view, "Zoom In", #selector(ReaderController.zoomIn), "=")
        readerItem(view, "Zoom Out", #selector(ReaderController.zoomOut), "-")
        readerItem(view, "Fit to Window", #selector(ReaderController.fitPage), "0")
        item(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

        let page = addMenu("Page")
        readerItem(page, "Previous Page", #selector(ReaderController.previousPage), "[")
        readerItem(page, "Next Page", #selector(ReaderController.nextPage), "]")
        page.addItem(.separator())
        readerItem(page, "Rotate Left", #selector(ReaderController.rotateLeft))
        readerItem(page, "Rotate Right", #selector(ReaderController.rotateRight))
        readerItem(page, "Move Page Earlier", #selector(ReaderController.moveEarlier))
        readerItem(page, "Move Page Later", #selector(ReaderController.moveLater))
        readerItem(page, "Insert PDF After Page…", #selector(ReaderController.insertPDF))
        readerItem(page, "Delete Current Page", #selector(ReaderController.deletePage))

        let window = addMenu("Window")
        item(window, "Welcome to Folio PDF", #selector(showWelcome), target: self)
        item(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        NSApp.windowsMenu = window
    }
}

let app = NSApplication.shared
let delegate = FolioApp()
app.setActivationPolicy(.regular)
app.delegate = delegate
DispatchQueue.main.async {
    if NSDocumentController.shared.documents.isEmpty { delegate.showWelcome() }
}
app.run()
