import Foundation
import PDFKit

public enum PaperKitError: LocalizedError, Equatable {
    case unreadable(String)
    case encrypted(String)
    case wrongPassword
    case empty(String)
    case invalidRange(String)
    case cannotRemoveAllPages
    case unsupportedImage(String)
    case pageTooLarge
    case writeFailed(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .unreadable(let name): "“\(name)” could not be opened. It may be damaged or not a PDF."
        case .encrypted(let name): "“\(name)” is password-protected."
        case .wrongPassword: "The password is incorrect."
        case .empty(let name): "“\(name)” has no pages."
        case .invalidRange(let text): "“\(text)” is not a valid page range."
        case .cannotRemoveAllPages: "A PDF must keep at least one page."
        case .unsupportedImage(let name): "“\(name)” is not a supported image."
        case .pageTooLarge: "The page is too large to render at this resolution. Choose a lower DPI."
        case .writeFailed(let detail): "The file could not be written: \(detail)"
        case .cancelled: "Cancelled."
        }
    }
}

/// Called with (completed, total). Work checks `Task.isCancelled` between pages.
public typealias ProgressHandler = (Int, Int) -> Void

func checkCancelled() throws {
    if Task.isCancelled { throw PaperKitError.cancelled }
}

public enum PDFLoader {
    /// Opens a PDF, unlocking it with `password` if it is locked.
    /// Throws for unreadable (corrupt/non-PDF), locked, and zero-page documents.
    public static func open(_ url: URL, password: String? = nil) throws -> PDFDocument {
        let name = url.lastPathComponent
        guard let doc = PDFDocument(url: url) else { throw PaperKitError.unreadable(name) }
        if doc.isLocked {
            guard let password else { throw PaperKitError.encrypted(name) }
            guard doc.unlock(withPassword: password) else { throw PaperKitError.wrongPassword }
        }
        guard doc.pageCount > 0 else { throw PaperKitError.empty(name) }
        return doc
    }
}

/// Features that some operations drop or invalidate.
public struct DocumentFeatures: Equatable, Sendable {
    public var isEncrypted = false
    public var hasSignatures = false
    public var hasFormFields = false
    public var hasAnnotations = false
    public var hasLinks = false
    public var hasOutline = false

    public init() {}

    public init(_ doc: PDFDocument) {
        isEncrypted = doc.isEncrypted
        hasOutline = (doc.outlineRoot?.numberOfChildren ?? 0) > 0
        for i in 0..<doc.pageCount {
            for annotation in doc.page(at: i)?.annotations ?? [] {
                switch annotation.type {
                case "Widget":
                    hasFormFields = true
                    if annotation.widgetFieldType == .signature { hasSignatures = true }
                case "Link": hasLinks = true
                case "Popup": break
                default: hasAnnotations = true
                }
            }
        }
    }
}

public struct DocumentInfo: Sendable {
    public var title, author, subject, creator, producer: String?
    public var keywords: [String]
    public var creationDate, modificationDate: Date?
    public var pageCount: Int
    public var version: String
    public var firstPageSize: CGSize
    public var isEncrypted, allowsCopying, allowsPrinting: Bool
    public var features: DocumentFeatures

    public init(_ doc: PDFDocument) {
        let attrs = doc.documentAttributes ?? [:]
        func string(_ key: PDFDocumentAttribute) -> String? {
            (attrs[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        title = string(.titleAttribute)
        author = string(.authorAttribute)
        subject = string(.subjectAttribute)
        creator = string(.creatorAttribute)
        producer = string(.producerAttribute)
        keywords = (attrs[PDFDocumentAttribute.keywordsAttribute] as? [String])
            ?? (attrs[PDFDocumentAttribute.keywordsAttribute] as? String).map { [$0] } ?? []
        creationDate = attrs[PDFDocumentAttribute.creationDateAttribute] as? Date
        modificationDate = attrs[PDFDocumentAttribute.modificationDateAttribute] as? Date
        pageCount = doc.pageCount
        version = "\(doc.majorVersion).\(doc.minorVersion)"
        firstPageSize = doc.page(at: 0).map { Render.displaySize(of: $0) } ?? .zero
        isEncrypted = doc.isEncrypted
        allowsCopying = doc.allowsCopying
        allowsPrinting = doc.allowsPrinting
        features = DocumentFeatures(doc)
    }
}

/// How an operation produces its output, which decides what is lost.
public enum OutputKind: Sendable {
    /// Pages are edited in a copy of the original document (rotate, remove, reorder).
    case editedInPlace
    /// Pages are copied into a new document (merge, split, extract).
    case newDocument
    /// Pages are redrawn with an overlay (watermark, page numbers).
    case redrawn
    /// Images are re-encoded; text and vector content are untouched.
    case reencoded
    /// Every page becomes a picture.
    case rasterized
}

public func warnings(for kind: OutputKind, features f: DocumentFeatures) -> [String] {
    var out: [String] = []
    if f.hasSignatures {
        out.append("This PDF is digitally signed. The output is a new file, so its signatures will no longer be valid.")
    }
    if f.isEncrypted {
        out.append("The original is encrypted. The output will be saved without password protection.")
    }
    switch kind {
    case .editedInPlace, .reencoded:
        break
    case .newDocument:
        if f.hasOutline { out.append("Bookmarks (the outline) are not carried into the new file.") }
        if f.hasFormFields { out.append("Form fields are copied with their pages but may stop working in the new file.") }
        if f.hasLinks { out.append("Links that jump to other pages may stop working.") }
    case .redrawn:
        if f.hasAnnotations || f.hasFormFields {
            out.append("Annotations and form fields are flattened into the page and can no longer be edited.")
        }
        if f.hasLinks { out.append("Links are removed.") }
        if f.hasOutline { out.append("Bookmarks (the outline) are removed.") }
    case .rasterized:
        out.append("Every page becomes an image: text can no longer be selected or searched, and links, forms, annotations and bookmarks are removed.")
    }
    return out
}
