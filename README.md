# PaperKit

A native macOS PDF utility focused on privacy, speed and ease of use. Built with Swift, SwiftUI, PDFKit,
Core Graphics, ImageIO and Quartz filters. **All processing happens on your Mac. PaperKit contains no
networking code and never uploads documents.**

## Tools

| Tool | What it does |
| --- | --- |
| Organize Pages | Thumbnail grid with drag-and-drop reordering, rotate, remove, extract selected pages, preview with zoom |
| Merge PDFs | Combine PDFs in the order you choose |
| Split PDF | Split by page ranges (`1-3, 4-6, 7-`) or every N pages |
| Images to PDF | One page per image. JPEGs are embedded unchanged, other formats losslessly |
| Export as Images | PNG or JPEG at 72–600 dpi, with a page selection (batch) |
| Watermark | Text or image, opacity, size and angle (batch) |
| Page Numbers | `{n}` / `{total}` format, position, start number, size (batch) |
| Reduce Size | Image re-encoding at three labelled quality levels, or rasterization (batch) |
| Inspect Metadata | Title, author, dates, version, page size, security, signatures, forms, links, bookmarks |

### Safety

- **Originals are never overwritten silently.** Saving uses a save panel, which asks before replacing a file.
  If you pick one of the input files, a second "Replace Original" warning appears. Batch results go into a
  folder you choose and always get new names (`report-numbered.pdf`, `report-numbered 2.pdf`, …).
  All writes are atomic, so an interrupted save never leaves a half-written file.
- **Encrypted PDFs** ask for the password, which is kept in memory only. Outputs are saved without
  encryption, and PaperKit warns you about that before you save.
- **Corrupt, empty (zero-page) and non-PDF files** are rejected with a clear message.
- **Feature-loss warnings** appear before saving:
  - Digitally signed PDFs: every output invalidates the signatures.
  - Merge, split and extract create a new document: bookmarks are dropped, and forms and internal links may stop working.
  - Watermark and page numbers redraw each page (vector content stays sharp): annotations and forms are flattened, and links and bookmarks are removed.
  - Rasterization: the text becomes an image.
- **Quality is preserved** unless you choose compression or rasterization. Page operations copy page objects
  and never re-encode them.
- **Compression vs rasterization.** "Compress images" re-encodes embedded images as JPEG and downsamples
  them, using a Quartz filter (the same mechanism as Preview's *Reduce File Size*). Text, vectors, links,
  forms and bookmarks are kept. "Rasterize pages" turns each page into a JPEG and is labelled as such.
- **Sizes are always real.** The original and resulting sizes are shown for every operation. A compression
  result that is not strictly smaller is reported as *Not reduced* and is not saved.
- **Large files.** Thumbnails render lazily, work runs off the main thread with a progress bar and a Cancel
  button, page rendering is capped at 16,000 px per side, and each page is processed inside its own autorelease pool.

## Requirements

- macOS 14 or later
- Xcode 16 or later (built and tested here with Xcode 27.2 / Swift 6.4)

## Build, test, run

```bash
cd ~/PaperKit
swift build                 # debug build
swift test                  # document-processing tests (Swift Testing)
swift run PaperKit          # run the app from the command line
```

To build a proper `.app` bundle (universal arm64 + x86_64, ad-hoc signed) plus a zip:

```bash
Scripts/build-app.sh        # → build/PaperKit.app, build/PaperKit.zip
open build/PaperKit.app
```

You can also open `Package.swift` in Xcode and run the `PaperKit` scheme.

### What the tests cover

`Tests/PaperKitCoreTests` generates its sample PDFs and images at runtime, so the repo holds no binary
fixtures. The tests cover:

- merge
- split (and range parsing)
- extract
- reorder and move
- rotate
- remove (including refusing to remove every page)
- images → PDF (page size from DPI, unsupported files)
- page export to PNG/JPEG (pixel size, no overwriting, oversize guard)
- text and image watermarks
- page numbers
- rotation kept when pages are redrawn
- metadata
- feature detection and warnings
- compression: image re-encoding shrinks image-heavy PDFs and keeps structure; rasterization drops text; a larger result is never reported as success
- encrypted (no password, wrong password, right password), corrupt, zero-byte, missing and zero-page PDFs
- unique output names
- cancellation

## Making a distributable release

### Unsigned / local option

`Scripts/build-app.sh` with no identity gives an **ad-hoc signed** app. It runs on the Mac that built it. On
other Macs Gatekeeper blocks it until the user right-clicks the app, chooses **Open**, and confirms (on
recent macOS: System Settings › Privacy & Security › *Open Anyway*). Share `build/PaperKit.zip` or add
`--dmg` for a disk image.

### Developer ID signed and notarized

You need an Apple Developer Program membership with a **Developer ID Application** certificate in your keychain.

1. Pick your bundle ID and version, then build, sign with the hardened runtime, and package:

   ```bash
   export BUNDLE_ID="com.yourcompany.PaperKit"   # default is com.example.PaperKit
   export VERSION="1.0.0"
   export SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
   Scripts/build-app.sh --dmg       # → build/PaperKit.app, build/PaperKit.zip, build/PaperKit.dmg (signed)
   ```

2. Store notary credentials once (use an app-specific password from appleid.apple.com):

   ```bash
   xcrun notarytool store-credentials paperkit-notary --apple-id "you@example.com" --team-id TEAMID
   ```

3. Notarize and staple the DMG. This notarizes the app inside it too:

   ```bash
   xcrun notarytool submit build/PaperKit.dmg --keychain-profile paperkit-notary --wait
   xcrun stapler staple build/PaperKit.dmg
   ```

   To ship a zip instead, submit `build/PaperKit.zip`, then staple the app (`xcrun stapler staple
   build/PaperKit.app`) and re-zip it with `ditto -c -k --keepParent build/PaperKit.app build/PaperKit.zip`.

4. Check the result:

   ```bash
   spctl --assess --type execute --verbose build/PaperKit.app
   spctl --assess --type open --context context:primary-signature --verbose build/PaperKit.dmg
   ```

#### Using Xcode's Archive instead

Open `Package.swift` in Xcode, choose **Product › Archive**, then use **Distribute App › Developer ID** in
the Organizer. It signs, notarizes and exports in one flow. A SwiftPM executable archives as a bare binary,
not an `.app`, so for an Xcode-only workflow create a macOS App project that adds this package's
`PaperKitCore` library and copies the files in `Sources/PaperKit`. The script above avoids that step.

### Sandboxing

The app is not sandboxed. It only reads files you drop or choose, and writes where you choose. For the Mac
App Store you would add an entitlements file with `com.apple.security.app-sandbox` and
`com.apple.security.files.user-selected.read-write`, and sign with it.

## Project layout

```
Package.swift
Sources/PaperKitCore/   document processing (no UI): loading, page ops, rendering, stamps, compression, output
Sources/PaperKit/       SwiftUI app: home, tool screens, organizer, shared components
Tests/PaperKitCoreTests/ generated-fixture tests
Scripts/build-app.sh    .app bundle, signing, zip/DMG
```

## Known limitations

- Metadata is inspect-only (no editing).
- PDFKit cannot parse a zero-page PDF, so the app reports it as "could not be opened" rather than "has no pages". Either way it is rejected safely.
- If you drop an encrypted PDF, the drag image can stay on screen until you close the password prompt. This is cosmetic.
- Images to PDF uses each image's own size and DPI. There is no fit-to-A4/Letter option.
- PDFKit does not save outlines (bookmarks) built in memory. Outlines that already exist in a file survive
  rotate, remove and reorder.
- "Compress images" uses the Quartz filter write option, which Apple does not document. If a future macOS
  ignores it, the result is not smaller and PaperKit says so instead of claiming success.
