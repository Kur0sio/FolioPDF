# Folio PDF

Folio PDF is a native Swift app for macOS. It uses AppKit for the interface and Apple's PDFKit to read and write PDFs. It has no third-party dependencies.
we are still working on this program it have a lot of bugs and problems we are working on fixing them and make the app run directly from applications and make it installable as a .dmg file after fixing all issues and bugs we will make Windows version of it.

## Run from Xcode

1. Open `FolioPDF.xcodeproj`.
2. Select the **FolioPDF** scheme and **My Mac** as the run destination.
3. Press **⌘R** to build and launch the app. The project and the VS Code build use the same files in `Sources/FolioPDF`.

## Run from VS Code

1. Open this folder in Visual Studio Code.
2. Press **⇧⌘B** to run **Folio PDF: Build and Run**. The task builds, signs, and opens `dist/Folio PDF.app`.
3. Open a PDF with **⌘O** or choose **Open PDF…**.

Building requires Apple's Command Line Tools for Xcode. If they are missing, install them with `xcode-select --install`. You can also run `./scripts/build-app --open` from the project directory.

## Read and edit

- Browse page thumbnails, type a page number in the footer, or zoom using the toolbar. Use **⌘F**, enter a search term, and press **Return**. Use **⌘G** and **⇧⌘G** to step through the results.
- Select text and click the highlighter. Use **Note** or **Text** to place an annotation. Drag with **Pen** to draw and use **Erase** to remove markup.
- Use the **Page** menu or the toolbar’s ellipsis to rotate, reorder, insert, or delete pages.
- Use **⌘Z** and **⇧⌘Z** to undo and redo edits. Press **⌘S** to save or **⇧⌘S** to save a separate copy.

Folio edits annotations and page order. Rewriting the text originally embedded in a PDF, OCR for scans, and password entry are outside the current feature set. Search requires searchable text. Folio opens supported encrypted PDFs in read-only mode.
