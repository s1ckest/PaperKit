import AppKit
import CoreText
import ImageIO
import PDFKit
import UniformTypeIdentifiers
@testable import PaperKitCore

/// Generates sample documents on the fly so the tests need no binary fixtures.
enum Fixtures {
    static let letter = CGSize(width: 612, height: 792)

    static func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PaperKitTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A text PDF: each page says "Page N" (or "<prefix> N") and has a red square near its top-left corner.
    static func textPDF(pages: Int, prefix: String = "Page", size: CGSize = letter, outline: Bool = false) -> Data {
        let data = NSMutableData()
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: nil, nil)!
        for n in stride(from: 1, through: pages, by: 1) {
            var box = CGRect(origin: .zero, size: size)
            ctx.beginPage(mediaBox: &box)
            ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            ctx.fill(CGRect(x: 20, y: size.height - 120, width: 100, height: 100))
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(prefix) \(n)", attributes: [
                .font: NSFont.systemFont(ofSize: 36), .foregroundColor: NSColor.black,
            ]))
            ctx.textPosition = CGPoint(x: 72, y: size.height / 2)
            CTLineDraw(line, ctx)
            ctx.endPage()
        }
        // PDFKit does not save outlines built in memory, so real-file outlines come from Core Graphics.
        if outline { CGPDFContextSetOutline(ctx, ["Children": [["Title": "Chapter", "Destination": 1]]] as CFDictionary) }
        ctx.closePDF()
        return data as Data
    }

    static func doc(_ data: Data) -> PDFDocument { PDFDocument(data: data)! }

    static func texts(_ doc: PDFDocument) -> [String] {
        (0..<doc.pageCount).map { doc.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    }

    /// A noisy RGB bitmap that compresses poorly with lossless encoding.
    static func noiseImage(width: Int = 1200, height: Int = 1200) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let pixels = ctx.data!.bindMemory(to: UInt8.self, capacity: ctx.bytesPerRow * height)
        var seed: UInt32 = 12345
        for y in 0..<height {
            for x in 0..<width {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = UInt8(truncatingIfNeeded: seed >> 24) / 4
                let i = y * ctx.bytesPerRow + x * 4
                pixels[i] = UInt8(x * 200 / width) &+ noise
                pixels[i + 1] = UInt8(y * 200 / height) &+ noise
                pixels[i + 2] = 128 &+ noise
            }
        }
        return ctx.makeImage()!
    }

    /// A PDF whose page is one large losslessly-embedded photo-like image.
    static func imagePDF(pages: Int = 2) -> Data {
        let data = NSMutableData()
        let ctx = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: nil, nil)!
        let image = noiseImage()
        for _ in 0..<pages {
            var box = CGRect(origin: .zero, size: letter)
            ctx.beginPage(mediaBox: &box)
            ctx.draw(image, in: CGRect(x: 0, y: 96, width: 612, height: 612))
            ctx.endPage()
        }
        ctx.closePDF()
        return data as Data
    }

    static func writeImage(_ image: CGImage, type: UTType, dpi: Double, to url: URL) {
        let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary)
        CGImageDestinationFinalize(dest)
    }

    static func encryptedPDF(userPassword: String, at url: URL) {
        doc(textPDF(pages: 2)).write(to: url, withOptions: [
            .userPasswordOption: userPassword, .ownerPasswordOption: userPassword + "-owner",
        ])
    }

    /// A syntactically valid PDF whose page tree is empty.
    static let zeroPagePDF = """
    %PDF-1.4
    1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
    2 0 obj << /Type /Pages /Kids [] /Count 0 >> endobj
    trailer << /Root 1 0 R /Size 3 >>
    %%EOF
    """
}
