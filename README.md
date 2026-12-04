# Folio PDF
<a  href="https://www.youtube.com" rate it there</a>,one to five stars.</p> >
Folio PDF is a native Swift app for macOS. It uses AppKit for the interface and Apple's PDFKit to read and write PDFs. Its bundled PDF helper uses qpdf to preserve form fields, page references, and encryption.

## Release Note 0.2.1

1. Click to mark answers. In Select mode, click a printed answer box or circle to add a blue checkmark. Click it again to clear it. You can mark multiple answers independently and save them with ⌘S.
2.  Sharper PDF markup. Checkmarks, pen strokes, and added text now render smoothly at high zoom. The fix applies to existing and new annotations and keeps them aligned on rotated and cropped pages.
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
- Choose **Replace** or **Edit > Edit PDF Text**, then click page text, a fillable text field, or a text-box annotation. Select and edit the text in place. Press **Return** to apply the edit or **Escape** to cancel it, and continue on any page. Arabic text edits use right-to-left layout. Folio uses OCR on image-only pages, including Arabic when supported by the installed macOS version. Changed text fits its original area and saves as searchable page text.
- Use the **Page** menu or the toolbar’s ellipsis to rotate, reorder, insert, or delete pages.
- Use **⌘Z** and **⇧⌘Z** to undo and redo edits. Press **⌘S** to save or **⇧⌘S** to save a separate copy.

Folio prompts for the document password when needed and enables the operations allowed by the PDF. Saving an edited encrypted document preserves its original passwords and permissions.

The universal helper in `Resources/QPDF` runs on Apple silicon and Intel Macs. Its source and rebuild script are in `scripts/pdf-helper`. The build script accepts the unpacked qpdf 12.4.2 and libjpeg-turbo 3.1.2 source directories and requires CMake and the Xcode command-line tools.
