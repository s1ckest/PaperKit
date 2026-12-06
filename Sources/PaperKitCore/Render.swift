import AppKit
import CoreText
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public enum ImageFormat: String, CaseIterable, Sendable {
    case png, jpeg
    var type: UTType { self == .png ? .png : .jpeg }
    public var fileExtension: String { self == .png ? "png" : "jpg" }
}

public enum Render {
    /// Largest bitmap edge we will allocate; prevents huge pages at high DPI from exhausting memory.
    public static let maxPixelEdge = 16_000

    /// Visible page size in points (crop box, with the page rotation applied).
    public static func displaySize(of page: PDFPage) -> CGSize {
        let box = page.bounds(for: .cropBox)
        return page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    /// Draws a page's visible content into a context whose origin is the page's bottom-left.
    /// `draw(with:to:)` already applies the page rotation and crop-box offset (verified by redrawKeepsRotation).
    static func drawPage(_ page: PDFPage, in ctx: CGContext) {
        ctx.saveGState()
        page.draw(with: .cropBox, to: ctx)
        ctx.restoreGState()
    }

    /// Renders a page to an sRGB bitmap on a white background.
    public static func image(of page: PDFPage, dpi: CGFloat) throws -> CGImage {
        let size = displaySize(of: page)
        let scale = dpi / 72
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        guard width > 0, height > 0, max(width, height) <= maxPixelEdge,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw PaperKitError.pageTooLarge }
        ctx.setFillColor(.white)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        drawPage(page, in: ctx)
        guard let image = ctx.makeImage() else { throw PaperKitError.pageTooLarge }
        return image
    }

    static func encode(_ image: CGImage, as format: ImageFormat, quality: Double, dpi: CGFloat) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil) else {
            throw PaperKitError.writeFailed("image encoder unavailable")
        }
        var props: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        if format == .jpeg { props[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw PaperKitError.writeFailed("image encoding failed") }
        return data as Data
    }

    /// Exports pages as image files into `folder`, never overwriting existing files.
    public static func exportImages(_ doc: PDFDocument, pages: [Int], format: ImageFormat, dpi: CGFloat,
                                    jpegQuality: Double = 0.9, baseName: String, folder: URL,
                                    progress: ProgressHandler? = nil) throws -> [URL] {
        let digits = String(doc.pageCount).count
        return try pages.enumerated().map { n, index in
            try checkCancelled()
            guard let page = doc.page(at: index) else { throw PaperKitError.invalidRange("\(index + 1)") }
            let data = try autoreleasepool {
                try encode(try image(of: page, dpi: dpi), as: format, quality: jpegQuality, dpi: dpi)
            }
            let number = String(repeating: "0", count: digits - String(index + 1).count) + String(index + 1)
            let url = Output.uniqueURL(folder.appendingPathComponent("\(baseName)-page\(number).\(format.fileExtension)"))
            try Output.write(data, to: url)
            progress?(n + 1, pages.count)
            return url
        }
    }

    /// Builds a new PDF by drawing every page (vector content is kept) and then `overlay` on top.
    /// Links, form fields and the outline do not survive; annotations are flattened (see OutputKind.redrawn).
    public static func redraw(_ doc: PDFDocument, progress: ProgressHandler? = nil,
                              overlay: (CGContext, CGRect, Int) -> Void) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw PaperKitError.writeFailed("could not create PDF context")
        }
        for i in 0..<doc.pageCount {
            try checkCancelled()
            guard let page = doc.page(at: i) else { continue }
            autoreleasepool {
                var box = CGRect(origin: .zero, size: displaySize(of: page))
                ctx.beginPage(mediaBox: &box)
                drawPage(page, in: ctx)
                overlay(ctx, box, i)
                ctx.endPage()
            }
            progress?(i + 1, doc.pageCount)
        }
        ctx.closePDF()
        return data as Data
    }

    /// Draws `text` centred at `center`, rotated by `degrees`, in the current context.
    static func drawText(_ text: String, fontSize: CGFloat, color: NSColor, center: CGPoint, degrees: CGFloat, in ctx: CGContext) {
        let attributed = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold), .foregroundColor: color,
        ])
        let line = CTLineCreateWithAttributedString(attributed)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: degrees * .pi / 180)
        ctx.textPosition = CGPoint(x: -bounds.midX, y: -bounds.midY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

// MARK: - Watermark and page numbers

public struct WatermarkOptions: Sendable {
    public enum Content: Sendable { case text(String), image(URL) }
    public var content: Content
    public var opacity: CGFloat = 0.25
    /// Text: font size in points. Image: width as a fraction of the page width.
    public var fontSize: CGFloat = 60
    public var imageScale: CGFloat = 0.5
    public var angle: CGFloat = 45

    public init(content: Content) { self.content = content }
}

public enum PageNumberPosition: String, CaseIterable, Sendable {
    case bottomCenter = "Bottom centre", bottomRight = "Bottom right", bottomLeft = "Bottom left"
    case topCenter = "Top centre", topRight = "Top right", topLeft = "Top left"
}

public struct PageNumberOptions: Sendable {
    /// `{n}` is the page number, `{total}` the number of pages.
    public var format = "{n}"
    public var position: PageNumberPosition = .bottomCenter
    public var startAt = 1
    public var fontSize: CGFloat = 11
    public var margin: CGFloat = 28
    public init() {}

    public func label(forPageIndex i: Int, pageCount: Int) -> String {
        format.replacingOccurrences(of: "{n}", with: String(startAt + i))
            .replacingOccurrences(of: "{total}", with: String(startAt + pageCount - 1))
    }
}

public enum Stamp {
    public static func watermark(_ doc: PDFDocument, _ options: WatermarkOptions, progress: ProgressHandler? = nil) throws -> Data {
        var image: CGImage?
        if case .image(let url) = options.content {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
            else { throw PaperKitError.unsupportedImage(url.lastPathComponent) }
            image = img
        }
        return try Render.redraw(doc, progress: progress) { ctx, box, _ in
            ctx.saveGState()
            ctx.setAlpha(options.opacity)
            let center = CGPoint(x: box.midX, y: box.midY)
            switch options.content {
            case .text(let text):
                Render.drawText(text, fontSize: options.fontSize, color: .gray, center: center, degrees: options.angle, in: ctx)
            case .image:
                guard let image else { break }
                let width = box.width * options.imageScale
                let height = width * CGFloat(image.height) / CGFloat(image.width)
                ctx.translateBy(x: center.x, y: center.y)
                ctx.rotate(by: options.angle * .pi / 180)
                ctx.draw(image, in: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
            }
            ctx.restoreGState()
        }
    }

    public static func pageNumbers(_ doc: PDFDocument, _ options: PageNumberOptions, progress: ProgressHandler? = nil) throws -> Data {
        let count = doc.pageCount
        return try Render.redraw(doc, progress: progress) { ctx, box, i in
            let m = options.margin
            let x: CGFloat, y: CGFloat
            switch options.position {
            case .bottomCenter, .topCenter: x = box.midX
            case .bottomLeft, .topLeft: x = box.minX + m
            case .bottomRight, .topRight: x = box.maxX - m
            }
            switch options.position {
            case .bottomCenter, .bottomLeft, .bottomRight: y = box.minY + m
            default: y = box.maxY - m
            }
            Render.drawText(options.label(forPageIndex: i, pageCount: count), fontSize: options.fontSize,
                            color: .black, center: CGPoint(x: x, y: y), degrees: 0, in: ctx)
        }
    }
}

// MARK: - Images to PDF

public enum ImageConverter {
    /// Builds a PDF with one page per image, sized from the image's pixel size and DPI (72 if unknown).
    /// Upright JPEGs are embedded as-is (no re-encoding); other images are embedded losslessly.
    public static func pdf(from urls: [URL], progress: ProgressHandler? = nil) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw PaperKitError.writeFailed("could not create PDF context")
        }
        for (n, url) in urls.enumerated() {
            try checkCancelled()
            try autoreleasepool {
                let image = try loadImage(url)
                var box = CGRect(x: 0, y: 0, width: image.size.width, height: image.size.height)
                ctx.beginPage(mediaBox: &box)
                ctx.draw(image.cgImage, in: box)
                ctx.endPage()
            }
            progress?(n + 1, urls.count)
        }
        ctx.closePDF()
        return data as Data
    }

    static func loadImage(_ url: URL) throws -> (cgImage: CGImage, size: CGSize) {
        let name = url.lastPathComponent
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let pixelWidth = props[kCGImagePropertyPixelWidth] as? Int,
              let pixelHeight = props[kCGImagePropertyPixelHeight] as? Int
        else { throw PaperKitError.unsupportedImage(name) }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let dpi = (props[kCGImagePropertyDPIWidth] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? 72
        let image: CGImage?
        if orientation == 1, CGImageSourceGetType(src) as String? == UTType.jpeg.identifier,
           let provider = CGDataProvider(url: url as CFURL) {
            image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        } else {
            // Decodes at full size with the EXIF orientation applied.
            image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(pixelWidth, pixelHeight),
            ] as CFDictionary)
        }
        guard let image else { throw PaperKitError.unsupportedImage(name) }
        let scale = 72 / dpi
        return (image, CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale))
    }
}
