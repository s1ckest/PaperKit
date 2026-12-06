import Foundation
import PDFKit
import Quartz

public enum CompressionMode: Hashable, Sendable {
    /// Genuine compression: embedded images are re-encoded as JPEG at `quality` (0–1) and
    /// downsampled to at most `maxDPI`. Text and vector graphics are untouched.
    case reencodeImages(quality: Double, maxDPI: Int)
    /// Rasterization: each page is rendered to one JPEG image. Text is no longer selectable.
    case rasterize(dpi: Int, quality: Double)

    public var isRasterizing: Bool { if case .rasterize = self { true } else { false } }
    public var outputKind: OutputKind { isRasterizing ? .rasterized : .reencoded }
}

public struct CompressionReport: Equatable, Sendable {
    public let originalBytes: Int64
    public let resultBytes: Int64

    public init(originalBytes: Int64, resultBytes: Int64) {
        self.originalBytes = originalBytes
        self.resultBytes = resultBytes
    }

    /// Only a strictly smaller result counts as compression.
    public var isReduction: Bool { resultBytes < originalBytes }
    public var savedFraction: Double {
        originalBytes > 0 ? Double(originalBytes - resultBytes) / Double(originalBytes) : 0
    }

    public var summary: String {
        let before = Output.format(originalBytes), after = Output.format(resultBytes)
        if isReduction {
            return "\(before) → \(after) (\(Int((savedFraction * 100).rounded()))% smaller)"
        }
        return "Not reduced: the result would be \(after), not smaller than the original \(before). Nothing was saved."
    }
}

public enum Compressor {
    /// Returns the compressed bytes only when they are smaller than the original.
    public static func compress(_ doc: PDFDocument, originalBytes: Int64, mode: CompressionMode,
                                progress: ProgressHandler? = nil) throws -> (data: Data?, report: CompressionReport) {
        let data: Data
        switch mode {
        case .reencodeImages(let quality, let maxDPI):
            progress?(0, 1)
            data = try reencodeImages(doc, quality: quality, maxDPI: maxDPI)
            progress?(1, 1)
        case .rasterize(let dpi, let quality):
            data = try rasterize(doc, dpi: CGFloat(dpi), quality: quality, progress: progress)
        }
        let report = CompressionReport(originalBytes: originalBytes, resultBytes: Int64(data.count))
        return (report.isReduction ? data : nil, report)
    }

    /// Writes the document through a Quartz filter (the mechanism behind Preview's "Reduce File Size"),
    /// which re-encodes and downsamples images while PDFKit keeps the document structure.
    /// shortcut: the "QuartzFilter" write option is undocumented; if a future macOS ignores it the result
    /// is simply not smaller and is reported as "Not reduced", never as success.
    static func reencodeImages(_ doc: PDFDocument, quality: Double, maxDPI: Int) throws -> Data {
        let settings: [String: Any] = [
            "Compression Quality": quality,
            "ImageCompression": "ImageJPEGCompress",
            "ImageScaleSettings": [
                "ImageResolution": maxDPI, "ImageScaleInterpolate": true, "ImageSizeMax": 100_000, "ImageSizeMin": 0,
            ],
        ]
        guard let filter = QuartzFilter(properties: [
            "FilterType": 1, "Name": "PaperKit image compression", "Domains": ["Applications": true],
            "FilterData": ["ColorSettings": ["ImageSettings": settings]],
        ]) else { throw PaperKitError.writeFailed("could not create the image compression filter") }
        // Written to a private temporary file because PDFKit applies filters only when writing to a URL.
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("PaperKit-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: temp) }
        guard doc.write(to: temp, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter]) else {
            throw PaperKitError.writeFailed("PDFKit could not re-encode this document")
        }
        return try Data(contentsOf: temp)
    }

    /// Each page becomes one JPEG-encoded image page at the page's original size.
    public static func rasterize(_ doc: PDFDocument, dpi: CGFloat, quality: Double, progress: ProgressHandler? = nil) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw PaperKitError.writeFailed("could not create PDF context")
        }
        for i in 0..<doc.pageCount {
            try checkCancelled()
            guard let page = doc.page(at: i) else { continue }
            try autoreleasepool {
                let jpeg = try Render.encode(try Render.image(of: page, dpi: dpi), as: .jpeg, quality: quality, dpi: dpi)
                // A JPEG-backed CGImage is embedded with its JPEG data rather than re-expanded.
                guard let provider = CGDataProvider(data: jpeg as CFData),
                      let image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
                else { throw PaperKitError.writeFailed("JPEG encoding failed") }
                var box = CGRect(origin: .zero, size: Render.displaySize(of: page))
                ctx.beginPage(mediaBox: &box)
                ctx.draw(image, in: box)
                ctx.endPage()
            }
            progress?(i + 1, doc.pageCount)
        }
        ctx.closePDF()
        return data as Data
    }
}
