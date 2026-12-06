import Foundation
import PDFKit

public enum Output {
    /// Returns `url` if nothing exists there, otherwise "name 2.ext", "name 3.ext", …
    public static func uniqueURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        let folder = url.deletingLastPathComponent()
        var n = 2
        while true {
            let candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    /// Atomic write: an interrupted save never leaves a half-written file at `url`.
    /// Callers decide whether replacing an existing file is allowed (the UI asks first).
    public static func write(_ data: Data, to url: URL) throws {
        do { try data.write(to: url, options: .atomic) } catch { throw PaperKitError.writeFailed(error.localizedDescription) }
    }

    public static func data(of doc: PDFDocument) throws -> Data {
        guard let data = doc.dataRepresentation() else { throw PaperKitError.writeFailed("PDFKit could not serialise the document") }
        return data
    }

    public static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    public static func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// "a.pdf" + "watermarked" → "a-watermarked.pdf" in `folder`, never an existing file.
    public static func derivedURL(from source: URL, suffix: String, ext: String = "pdf", in folder: URL) -> URL {
        let base = source.deletingPathExtension().lastPathComponent
        return uniqueURL(folder.appendingPathComponent("\(base)-\(suffix).\(ext)"))
    }
}
