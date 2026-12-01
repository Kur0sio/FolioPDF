# Folio PDF

Folio PDF is a native Swift app for macOS. It uses AppKit for the interface and Apple's PDFKit to read and write PDFs. Its bundled PDF helper uses qpdf to preserve form fields, page references, and encryption.

## Release Note 0.2.0

1. Existing text cannot be replaced:  I used the Text tool on a page containing “Original total is 120 dollars.” Folio saved my addition as a separate annotation. The original sentence remained visible and searchable. The app also has no tool to rewrite words in a scanned image.

2. Inserting a PDF can break fillable forms: I inserted a page containing a named field with the value `B-203`. After saving, the page heading survived, but the field disappeared in an independent viewer and was missing from the document’s form-field list. 

3. Password-protected PDFs have no unlock workflow: The source rejects locked PDFs before displaying them. It also disables editing and saving for every encrypted PDF, including ones that open without a password and grant editing permission.

--THOSE BUGS HAS BEN SOLVED-- 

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
