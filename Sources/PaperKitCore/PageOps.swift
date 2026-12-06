import Foundation
import PDFKit

/// Structural page operations. Page indexes are 0-based; user-facing ranges are 1-based.
/// None of these re-encode page content, so original quality is preserved.
public enum PageOps {
    /// Parses "1-3, 5, 8-" (1-based, inclusive; "8-" means to the end) into 0-based ranges.
    public static func parseRanges(_ text: String, pageCount: Int) throws -> [ClosedRange<Int>] {
        let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { throw PaperKitError.invalidRange(text) }
        return try parts.map { part in
            let bounds = part.split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            let first = Int(bounds[0])
            let last: Int?
            switch bounds.count {
            case 1: last = first
            case 2: last = bounds[1].isEmpty ? pageCount : Int(bounds[1])
            default: last = nil
            }
            guard let first, let last, first >= 1, last <= pageCount, first <= last else {
                throw PaperKitError.invalidRange(part)
            }
            return (first - 1)...(last - 1)
        }
    }

    /// Ranges of `size` pages each, covering the whole document.
    public static func chunks(of size: Int, pageCount: Int) -> [ClosedRange<Int>] {
        guard size > 0 else { return [] }
        return stride(from: 0, to: pageCount, by: size).map { $0...min($0 + size, pageCount) - 1 }
    }

    /// Copies the given pages, in order, into a new document.
    public static func extract(_ doc: PDFDocument, pages: [Int], progress: ProgressHandler? = nil) throws -> PDFDocument {
        let out = PDFDocument()
        for (n, index) in pages.enumerated() {
            try checkCancelled()
            guard let page = doc.page(at: index)?.copy() as? PDFPage else {
                throw PaperKitError.invalidRange("\(index + 1)")
            }
            out.insert(page, at: out.pageCount)
            progress?(n + 1, pages.count)
        }
        return out
    }

    public static func merge(_ docs: [PDFDocument], progress: ProgressHandler? = nil) throws -> PDFDocument {
        let out = PDFDocument()
        let total = docs.reduce(0) { $0 + $1.pageCount }
        for doc in docs {
            for i in 0..<doc.pageCount {
                try checkCancelled()
                if let page = doc.page(at: i)?.copy() as? PDFPage { out.insert(page, at: out.pageCount) }
                progress?(out.pageCount, total)
            }
        }
        return out
    }

    public static func split(_ doc: PDFDocument, ranges: [ClosedRange<Int>]) throws -> [PDFDocument] {
        try ranges.map { try extract(doc, pages: Array($0)) }
    }

    /// Moves one page within `doc` (in place).
    public static func move(_ doc: PDFDocument, from: Int, to: Int) {
        guard from != to, let page = doc.page(at: from) else { return }
        doc.removePage(at: from)
        doc.insert(page, at: to)
    }

    /// Rearranges `doc` in place so that new page i is old page order[i]. `order` must be a permutation.
    public static func reorder(_ doc: PDFDocument, order: [Int]) throws {
        guard order.sorted() == Array(0..<doc.pageCount) else {
            throw PaperKitError.invalidRange(order.map { String($0 + 1) }.joined(separator: ","))
        }
        let pages = order.compactMap { doc.page(at: $0) }
        for i in stride(from: doc.pageCount - 1, through: 0, by: -1) { doc.removePage(at: i) }
        for page in pages { doc.insert(page, at: doc.pageCount) }
    }

    /// Rotates pages in place by a multiple of 90 degrees (positive = clockwise).
    public static func rotate(_ doc: PDFDocument, pages: [Int], by degrees: Int) {
        for i in pages {
            guard let page = doc.page(at: i) else { continue }
            page.rotation = ((page.rotation + degrees) % 360 + 360) % 360
        }
    }

    public static func remove(_ doc: PDFDocument, pages: [Int]) throws {
        let unique = Set(pages).filter { $0 >= 0 && $0 < doc.pageCount }
        guard unique.count < doc.pageCount else { throw PaperKitError.cannotRemoveAllPages }
        for i in unique.sorted(by: >) { doc.removePage(at: i) }
    }
}
