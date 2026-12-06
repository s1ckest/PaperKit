import AppKit
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import PaperKitCore

@Suite struct PageOperationTests {
    @Test func merge() throws {
        let a = Fixtures.doc(Fixtures.textPDF(pages: 2, prefix: "A"))
        let b = Fixtures.doc(Fixtures.textPDF(pages: 3, prefix: "B"))
        var calls = 0
        let merged = try PageOps.merge([a, b]) { _, _ in calls += 1 }
        #expect(Fixtures.texts(merged) == ["A 1", "A 2", "B 1", "B 2", "B 3"])
        #expect(calls == 5)
        // Inputs are untouched.
        #expect(a.pageCount == 2 && b.pageCount == 3)
        // Survives a save/reload round trip.
        #expect(PDFDocument(data: try Output.data(of: merged))?.pageCount == 5)
    }

    @Test func parseRanges() throws {
        #expect(try PageOps.parseRanges("1-3, 5, 8-", pageCount: 10) == [0...2, 4...4, 7...9])
        #expect(try PageOps.parseRanges(" 2 ", pageCount: 2) == [1...1])
        for bad in ["", "0", "4-2", "1-11", "a", "1-2-3", ","] {
            #expect(throws: PaperKitError.self) { try PageOps.parseRanges(bad, pageCount: 10) }
        }
        #expect(PageOps.chunks(of: 2, pageCount: 5) == [0...1, 2...3, 4...4])
    }

    @Test func split() throws {
        let doc = Fixtures.doc(Fixtures.textPDF(pages: 6))
        let parts = try PageOps.split(doc, ranges: try PageOps.parseRanges("1-2, 3-5, 6", pageCount: 6))
        #expect(parts.map(\.pageCount) == [2, 3, 1])
        #expect(Fixtures.texts(parts[1]) == ["Page 3", "Page 4", "Page 5"])
        #expect(doc.pageCount == 6)
    }

    @Test func extract() throws {
        let doc = Fixtures.doc(Fixtures.textPDF(pages: 4))
        #expect(Fixtures.texts(try PageOps.extract(doc, pages: [3, 0])) == ["Page 4", "Page 1"])
        #expect(throws: PaperKitError.self) { try PageOps.extract(doc, pages: [9]) }
    }

    @Test func reorderAndMove() throws {
        let doc = Fixtures.doc(Fixtures.textPDF(pages: 3))
        try PageOps.reorder(doc, order: [2, 0, 1])
        #expect(Fixtures.texts(doc) == ["Page 3", "Page 1", "Page 2"])
        PageOps.move(doc, from: 0, to: 2)
        #expect(Fixtures.texts(doc) == ["Page 1", "Page 2", "Page 3"])
        #expect(throws: PaperKitError.self) { try PageOps.reorder(doc, order: [0, 0, 1]) }
        let reloaded = Fixtures.doc(try Output.data(of: doc))
        #expect(Fixtures.texts(reloaded) == ["Page 1", "Page 2", "Page 3"])
    }

    @Test func rotate() throws {
        let doc = Fixtures.doc(Fixtures.textPDF(pages: 3))
        PageOps.rotate(doc, pages: [0, 2], by: 90)
        PageOps.rotate(doc, pages: [1], by: -90)
        #expect((0..<3).map { doc.page(at: $0)!.rotation } == [90, 270, 90])
        PageOps.rotate(doc, pages: [0], by: 270)
        #expect(doc.page(at: 0)!.rotation == 0)
        let reloaded = Fixtures.doc(try Output.data(of: doc))
        #expect(reloaded.page(at: 1)!.rotation == 270)
    }

    @Test func remove() throws {
        let doc = Fixtures.doc(Fixtures.textPDF(pages: 3))
        try PageOps.remove(doc, pages: [1, 1])
        #expect(Fixtures.texts(doc) == ["Page 1", "Page 3"])
        #expect(throws: PaperKitError.cannotRemoveAllPages) { try PageOps.remove(doc, pages: [0, 1]) }
        #expect(doc.pageCount == 2)
    }
}

@Suite struct RenderingTests {
    @Test func imagesToPDF() throws {
        let dir = try Fixtures.tempDir()
        let png = dir.appendingPathComponent("a.png"), jpg = dir.appendingPathComponent("b.jpg")
        Fixtures.writeImage(Fixtures.noiseImage(width: 200, height: 100), type: .png, dpi: 144, to: png)
        Fixtures.writeImage(Fixtures.noiseImage(width: 300, height: 600), type: .jpeg, dpi: 72, to: jpg)
        let doc = Fixtures.doc(try ImageConverter.pdf(from: [png, jpg]))
        #expect(doc.pageCount == 2)
        #expect(doc.page(at: 0)!.bounds(for: .mediaBox).size == CGSize(width: 100, height: 50)) // 200 px at 144 dpi
        #expect(doc.page(at: 1)!.bounds(for: .mediaBox).size == CGSize(width: 300, height: 600))

        let text = dir.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: text)
        #expect(throws: PaperKitError.unsupportedImage("notes.txt")) { try ImageConverter.pdf(from: [text]) }
    }

    @Test func exportPages() throws {
        let dir = try Fixtures.tempDir()
        let doc = Fixtures.doc(Fixtures.textPDF(pages: 3))
        // An existing file with the target name must not be overwritten.
        let existing = dir.appendingPathComponent("doc-page1.png")
        try Data("keep".utf8).write(to: existing)

        let pngs = try Render.exportImages(doc, pages: [0, 2], format: .png, dpi: 144, baseName: "doc", folder: dir)
        #expect(pngs.map(\.lastPathComponent) == ["doc-page1 2.png", "doc-page3.png"])
        #expect(try Data(contentsOf: existing) == Data("keep".utf8))
        let src = CGImageSourceCreateWithURL(pngs[0] as CFURL, nil)!
        #expect(CGImageSourceGetType(src) as String? == UTType.png.identifier)
        let image = CGImageSourceCreateImageAtIndex(src, 0, nil)!
        #expect(image.width == 1224 && image.height == 1584)

        let jpgs = try Render.exportImages(doc, pages: [1], format: .jpeg, dpi: 72, jpegQuality: 0.5, baseName: "doc", folder: dir)
        #expect(CGImageSourceGetType(CGImageSourceCreateWithURL(jpgs[0] as CFURL, nil)!) as String? == UTType.jpeg.identifier)

        #expect(throws: PaperKitError.pageTooLarge) {
            try Render.exportImages(doc, pages: [0], format: .png, dpi: 3000, baseName: "huge", folder: dir)
        }
    }

    @Test func textWatermark() throws {
        let doc = Fixtures.doc(Fixtures.textPDF(pages: 2))
        let out = Fixtures.doc(try Stamp.watermark(doc, WatermarkOptions(content: .text("CONFIDENTIAL"))))
        #expect(out.pageCount == 2)
        for text in Fixtures.texts(out) {
            #expect(text.contains("CONFIDENTIAL"))
            #expect(text.contains("Page")) // original text is still real text, not an image
        }
    }

    @Test func imageWatermark() throws {
        let dir = try Fixtures.tempDir()
        let logo = dir.appendingPathComponent("logo.png")
        Fixtures.writeImage(Fixtures.noiseImage(width: 64, height: 32), type: .png, dpi: 72, to: logo)
        var options = WatermarkOptions(content: .image(logo))
        options.opacity = 1
        options.angle = 0
        let out = Fixtures.doc(try Stamp.watermark(Fixtures.doc(Fixtures.textPDF(pages: 1)), options))
        // The page centre was white before; now it is covered by the image.
        let centre = try pixel(of: out.page(at: 0)!, atFraction: CGPoint(x: 0.5, y: 0.5))
        #expect(centre != [255, 255, 255])
        #expect(throws: PaperKitError.self) {
            try Stamp.watermark(out, WatermarkOptions(content: .image(dir.appendingPathComponent("missing.png"))))
        }
    }

    @Test func pageNumbers() throws {
        let doc = Fixtures.doc(Fixtures.textPDF(pages: 3))
        var options = PageNumberOptions()
        options.format = "Page {n} of {total}"
        let texts = Fixtures.texts(Fixtures.doc(try Stamp.pageNumbers(doc, options)))
        #expect(texts[0].contains("Page 1 of 3"))
        #expect(texts[2].contains("Page 3 of 3"))
        options.startAt = 5
        options.format = "{n}"
        #expect(options.label(forPageIndex: 1, pageCount: 3) == "6")
    }

    /// Redrawing (watermark/page numbers) must keep the visible orientation of rotated pages.
    @Test func redrawKeepsRotation() throws {
        let doc = Fixtures.doc(Fixtures.textPDF(pages: 1))
        PageOps.rotate(doc, pages: [0], by: 90)
        let out = Fixtures.doc(try Render.redraw(doc) { _, _, _ in })
        let page = out.page(at: 0)!
        #expect(page.rotation == 0)
        #expect(page.bounds(for: .mediaBox).size == CGSize(width: 792, height: 612))
        // The red square sits at the top-left of the unrotated page, so top-right once turned clockwise.
        let red = try pixel(of: page, atFraction: CGPoint(x: 0.9, y: 0.1)) // colour-managed, so not exactly 255,0,0
        #expect(red[0] > 200 && red[1] < 110 && red[2] < 110)
        #expect(try pixel(of: page, atFraction: CGPoint(x: 0.1, y: 0.1)) == [255, 255, 255])
        // PDFKit's own thumbnail of the rotated original is an independent reference.
        let thumb = NSBitmapImageRep(data: doc.page(at: 0)!.thumbnail(of: CGSize(width: 396, height: 396), for: .cropBox).tiffRepresentation!)!
        let reference = thumb.colorAt(x: Int(0.9 * Double(thumb.pixelsWide)), y: Int(0.1 * Double(thumb.pixelsHigh)))!
        #expect(reference.redComponent > 0.8 && reference.greenComponent < 0.45)
    }

    /// RGB of the rendered page at a fractional position (origin top-left).
    func pixel(of page: PDFPage, atFraction p: CGPoint) throws -> [UInt8] {
        let image = try Render.image(of: page, dpi: 36)
        let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let x = Int(p.x * CGFloat(image.width - 1)), y = Int(p.y * CGFloat(image.height - 1))
        let bytes = ctx.data!.bindMemory(to: UInt8.self, capacity: image.width * image.height * 4)
        let i = y * image.width * 4 + x * 4 // bitmap memory rows start at the top
        return [bytes[i], bytes[i + 1], bytes[i + 2]]
    }
}

@Suite struct MetadataAndCompressionTests {
    @Test func metadata() throws {
        let doc = Fixtures.doc(Fixtures.textPDF(pages: 2))
        doc.documentAttributes = [
            PDFDocumentAttribute.titleAttribute: "Quarterly Report",
            PDFDocumentAttribute.authorAttribute: "Example Author",
            PDFDocumentAttribute.keywordsAttribute: ["finance", "q3"],
        ]
        let info = DocumentInfo(Fixtures.doc(try Output.data(of: doc)))
        #expect(info.title == "Quarterly Report")
        #expect(info.author == "Example Author")
        #expect(info.keywords == ["finance", "q3"])
        #expect(info.pageCount == 2)
        #expect(info.firstPageSize == Fixtures.letter)
        #expect(!info.isEncrypted)
        #expect(info.features == DocumentFeatures())
    }

    @Test func featureDetectionAndWarnings() throws {
        let doc = Fixtures.doc(Fixtures.textPDF(pages: 2, outline: true))
        let page = doc.page(at: 0)!
        let link = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 50, height: 20), forType: .link, withProperties: nil)
        link.destination = PDFDestination(page: doc.page(at: 1)!, at: .zero)
        page.addAnnotation(link)
        let field = PDFAnnotation(bounds: CGRect(x: 100, y: 10, width: 150, height: 20), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text
        field.fieldName = "name"
        page.addAnnotation(field)

        let features = DocumentFeatures(Fixtures.doc(try Output.data(of: doc)))
        #expect(features.hasLinks && features.hasFormFields && features.hasOutline)
        #expect(!features.hasSignatures && !features.isEncrypted)

        // In-place edits (rotate/remove/reorder) keep a file's outline; a new document (extract) does not.
        let reloaded = Fixtures.doc(try Output.data(of: doc))
        PageOps.rotate(reloaded, pages: [0], by: 90)
        #expect(DocumentFeatures(Fixtures.doc(try Output.data(of: reloaded))).hasOutline)
        #expect(!DocumentFeatures(try PageOps.extract(reloaded, pages: [0, 1])).hasOutline)

        #expect(warnings(for: .editedInPlace, features: features).isEmpty)
        #expect(warnings(for: .newDocument, features: features).count == 3)
        #expect(warnings(for: .redrawn, features: features).count == 3)
        #expect(warnings(for: .rasterized, features: DocumentFeatures()).count == 1)

        var signed = DocumentFeatures()
        signed.hasSignatures = true
        for kind in [OutputKind.editedInPlace, .newDocument, .redrawn, .reencoded, .rasterized] {
            #expect(warnings(for: kind, features: signed).contains { $0.contains("signatures will no longer be valid") })
        }
    }

    @Test func compressionReportNeverClaimsGrowthAsSuccess() {
        #expect(CompressionReport(originalBytes: 1000, resultBytes: 400).isReduction)
        #expect(!CompressionReport(originalBytes: 1000, resultBytes: 1000).isReduction)
        let larger = CompressionReport(originalBytes: 1000, resultBytes: 1500)
        #expect(!larger.isReduction)
        #expect(larger.summary.hasPrefix("Not reduced"))
        #expect(CompressionReport(originalBytes: 1000, resultBytes: 400).summary.contains("60% smaller"))
    }

    @Test func reencodingImagesShrinksImageHeavyPDF() throws {
        let data = Fixtures.imagePDF()
        let result = try Compressor.compress(Fixtures.doc(data), originalBytes: Int64(data.count),
                                             mode: .reencodeImages(quality: 0.6, maxDPI: 150))
        #expect(result.report.isReduction)
        let out = try #require(result.data)
        #expect(out.count < data.count / 2)
        #expect(Int64(out.count) == result.report.resultBytes)
        #expect(Fixtures.doc(out).pageCount == 2)
        #expect(Fixtures.doc(out).page(at: 0)!.bounds(for: .mediaBox).size == Fixtures.letter)
    }

    /// Re-encoding goes through PDFKit's writer, so links, form fields and the outline stay.
    @Test func reencodingKeepsDocumentStructure() throws {
        let doc = Fixtures.doc(Fixtures.textPDF(pages: 2, outline: true))
        let link = PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 50, height: 20), forType: .link, withProperties: nil)
        link.url = URL(string: "https://example.com")
        doc.page(at: 0)!.addAnnotation(link)
        let field = PDFAnnotation(bounds: CGRect(x: 100, y: 10, width: 150, height: 20), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text
        field.fieldName = "name"
        doc.page(at: 0)!.addAnnotation(field)
        let data = try Compressor.reencodeImages(doc, quality: 0.5, maxDPI: 96)
        let features = DocumentFeatures(Fixtures.doc(data))
        #expect(features.hasLinks && features.hasFormFields && features.hasOutline)
    }

    /// Genuine compression must keep text as text (unlike rasterization).
    @Test func reencodingKeepsTextSelectable() throws {
        let data = Fixtures.textPDF(pages: 2)
        let result = try Compressor.compress(Fixtures.doc(data), originalBytes: Int64(data.count),
                                             mode: .reencodeImages(quality: 0.5, maxDPI: 96))
        // Whether or not a text-only file shrinks, the report must match the real sizes.
        #expect(result.report.isReduction == (result.report.resultBytes < result.report.originalBytes))
        #expect((result.data == nil) == !result.report.isReduction)
        let raster = try Compressor.rasterize(Fixtures.doc(data), dpi: 72, quality: 0.5)
        #expect(Fixtures.texts(Fixtures.doc(raster)).allSatisfy { $0.isEmpty })
    }

    @Test func rasterizingShrinksImagePDFButNotTextPDF() throws {
        let images = Fixtures.imagePDF()
        let small = try Compressor.compress(Fixtures.doc(images), originalBytes: Int64(images.count),
                                            mode: .rasterize(dpi: 72, quality: 0.5))
        #expect(small.report.isReduction && small.data != nil)
        #expect(Fixtures.doc(small.data!).page(at: 0)!.bounds(for: .mediaBox).size == Fixtures.letter)

        // A small vector text page grows when turned into a 300 dpi image: no output, not reported as success.
        let text = Fixtures.textPDF(pages: 1)
        let big = try Compressor.compress(Fixtures.doc(text), originalBytes: Int64(text.count),
                                          mode: .rasterize(dpi: 300, quality: 0.95))
        #expect(!big.report.isReduction)
        #expect(big.data == nil)
        #expect(big.report.resultBytes > big.report.originalBytes)
    }
}

@Suite struct EdgeCaseTests {
    @Test func encrypted() throws {
        let url = try Fixtures.tempDir().appendingPathComponent("locked.pdf")
        Fixtures.encryptedPDF(userPassword: "secret", at: url)
        #expect(throws: PaperKitError.encrypted("locked.pdf")) { try PDFLoader.open(url) }
        #expect(throws: PaperKitError.wrongPassword) { try PDFLoader.open(url, password: "nope") }
        let doc = try PDFLoader.open(url, password: "secret")
        #expect(doc.pageCount == 2)
        let features = DocumentFeatures(doc)
        #expect(features.isEncrypted)
        #expect(warnings(for: .editedInPlace, features: features).contains { $0.contains("without password protection") })
        // Operations work once unlocked.
        #expect(Fixtures.texts(try PageOps.extract(doc, pages: [1])) == ["Page 2"])
    }

    @Test func corrupt() throws {
        let dir = try Fixtures.tempDir()
        let garbage = dir.appendingPathComponent("garbage.pdf")
        try Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: garbage)
        #expect(throws: PaperKitError.unreadable("garbage.pdf")) { try PDFLoader.open(garbage) }

        let zeroBytes = dir.appendingPathComponent("zero.pdf")
        try Data().write(to: zeroBytes)
        #expect(throws: PaperKitError.unreadable("zero.pdf")) { try PDFLoader.open(zeroBytes) }

        let missing = dir.appendingPathComponent("missing.pdf")
        #expect(throws: PaperKitError.unreadable("missing.pdf")) { try PDFLoader.open(missing) }
    }

    @Test func emptyDocument() throws {
        let url = try Fixtures.tempDir().appendingPathComponent("empty.pdf")
        try Data(Fixtures.zeroPagePDF.utf8).write(to: url)
        do {
            _ = try PDFLoader.open(url)
            Issue.record("a zero-page PDF must not open")
        } catch let error as PaperKitError {
            // PDFKit either parses it (0 pages) or rejects it outright; both are reported, never crash.
            #expect(error == .empty("empty.pdf") || error == .unreadable("empty.pdf"))
        }
    }

    @Test func uniqueOutputNames() throws {
        let dir = try Fixtures.tempDir()
        let target = dir.appendingPathComponent("out.pdf")
        #expect(Output.uniqueURL(target) == target)
        try Output.write(Data("1".utf8), to: target)
        #expect(Output.uniqueURL(target).lastPathComponent == "out 2.pdf")
        let source = dir.appendingPathComponent("report.pdf")
        #expect(Output.derivedURL(from: source, suffix: "numbered", in: dir).lastPathComponent == "report-numbered.pdf")
    }

    @Test func cancellationStopsWork() async throws {
        let doc = Fixtures.doc(Fixtures.textPDF(pages: 50))
        let task = Task { () throws -> PDFDocument in
            withUnsafeCurrentTask { $0?.cancel() }
            return try PageOps.extract(doc, pages: Array(0..<50))
        }
        await #expect(throws: PaperKitError.cancelled) { try await task.value }
    }
}
