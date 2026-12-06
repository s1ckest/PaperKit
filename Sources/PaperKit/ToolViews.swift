import PDFKit
import PaperKitCore
import SwiftUI
import UniformTypeIdentifiers

/// Applies `process` to each input and writes the results (one file → save panel, several → folder).
/// A failure in one file is reported and the rest continue; cancelling stops the batch.
@MainActor func runBatch(_ inputs: [LoadedPDF], suffix: String, title: String, job: Job,
                         process: @escaping (LoadedPDF, @escaping ProgressHandler) throws -> (data: Data?, note: String?)) {
    guard let urls = chooseDestinations(for: inputs, suffix: suffix) else { return }
    job.run(title) { progress in
        var lines: [ResultLine] = []
        for (i, (input, url)) in zip(inputs, urls).enumerated() {
            do {
                let result = try process(input) { done, total in
                    progress(Int((Double(i) + Double(done) / Double(max(total, 1))) * 1000), inputs.count * 1000)
                }
                if let data = result.data {
                    try Output.write(data, to: url)
                    lines.append(ResultLine(text: result.note ?? sizeLine(url.lastPathComponent, from: input.bytes, to: Int64(data.count)), url: url))
                } else {
                    lines.append(ResultLine(text: result.note ?? "\(input.name): nothing to save", ok: false))
                }
            } catch PaperKitError.cancelled {
                throw PaperKitError.cancelled
            } catch {
                lines.append(ResultLine(text: "\(input.name): \(error.localizedDescription)", ok: false))
            }
        }
        return lines
    }
}

// MARK: - Merge

struct MergeView: View {
    @State private var inputs = PDFInputs(multiple: true)
    @State private var job = Job()

    var body: some View {
        ToolPage(tool: .merge) {
            PDFInputSection(inputs: inputs, reorderable: true)
            WarningsSection(warnings: inputs.warnings(.newDocument))
            ActionSection(label: "Merge & Save…", enabled: inputs.items.count >= 2, job: job, action: merge)
        }
    }

    private func merge() {
        let items = inputs.items, total = inputs.totalBytes
        guard let url = Panels.savePDF(suggested: "Merged.pdf", sources: items.map(\.url)) else { return }
        job.run("Merging") { progress in
            let merged = try PageOps.merge(items.map(\.doc), progress: progress)
            let data = try Output.data(of: merged)
            try Output.write(data, to: url)
            return [ResultLine(text: "Saved \(url.lastPathComponent): \(merged.pageCount) pages. Inputs \(Output.format(total)) → \(Output.format(Int64(data.count)))", url: url)]
        }
    }
}

// MARK: - Split

struct SplitView: View {
    enum Mode: String, CaseIterable { case ranges = "Page ranges", every = "Every N pages" }
    @State private var inputs = PDFInputs(multiple: false)
    @State private var job = Job()
    @State private var mode = Mode.ranges
    @State private var ranges = ""
    @State private var every = 1

    private var pageCount: Int { inputs.first?.doc.pageCount ?? 0 }
    private var planned: [ClosedRange<Int>]? {
        guard pageCount > 0 else { return nil }
        return mode == .ranges ? try? PageOps.parseRanges(ranges, pageCount: pageCount) : PageOps.chunks(of: every, pageCount: pageCount)
    }

    var body: some View {
        ToolPage(tool: .split) {
            PDFInputSection(inputs: inputs)
            if pageCount > 0 {
                Section("Split") {
                    Picker("Split by", selection: $mode) { ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) } }
                        .pickerStyle(.segmented)
                    if mode == .ranges {
                        TextField("Ranges", text: $ranges, prompt: Text("e.g. 1-3, 4-6, 7-"))
                        Text("Each range becomes its own PDF. “7-” means page 7 to the end. Pages 1–\(pageCount).")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Stepper("Every \(every) page\(every == 1 ? "" : "s")", value: $every, in: 1...max(1, pageCount))
                    }
                    if let planned {
                        Text("Creates \(planned.count) file\(planned.count == 1 ? "" : "s"): " + planned.prefix(6).map(label).joined(separator: ", ") + (planned.count > 6 ? ", …" : ""))
                            .foregroundStyle(.secondary)
                    } else if !ranges.isEmpty {
                        Label("Enter ranges between 1 and \(pageCount), like 1-3, 5.", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    }
                }
            }
            WarningsSection(warnings: inputs.warnings(.newDocument))
            ActionSection(label: "Split into Folder…", enabled: planned != nil, job: job, action: split)
        }
    }

    private func label(_ range: ClosedRange<Int>) -> String {
        range.count == 1 ? "p. \(range.lowerBound + 1)" : "pp. \(range.lowerBound + 1)–\(range.upperBound + 1)"
    }

    private func split() {
        guard let input = inputs.first, let planned, let folder = Panels.chooseFolder(near: input.url) else { return }
        job.run("Splitting") { progress in
            try planned.enumerated().map { n, range in
                let part = try PageOps.extract(input.doc, pages: Array(range))
                let suffix = range.count == 1 ? "page-\(range.lowerBound + 1)" : "pages-\(range.lowerBound + 1)-\(range.upperBound + 1)"
                let url = Output.derivedURL(from: input.url, suffix: suffix, in: folder)
                let data = try Output.data(of: part)
                try Output.write(data, to: url)
                progress(n + 1, planned.count)
                return ResultLine(text: "\(url.lastPathComponent): \(range.count) pages, \(Output.format(Int64(data.count)))", url: url)
            }
        }
    }
}

// MARK: - Images to PDF

struct ImagesToPDFView: View {
    @State private var images: [URL] = []
    @State private var job = Job()

    var body: some View {
        ToolPage(tool: .imagesToPDF) {
            Section("Images") {
                DropZone(types: [.image], multiple: true, prompt: "Drop images here (JPEG, PNG, HEIC, TIFF…)") { add($0) }
                ForEach(Array(images.enumerated()), id: \.element) { index, url in
                    FileRow(name: url.lastPathComponent, detail: Output.format(Output.fileSize(url)), index: index, count: images.count,
                            reorderable: true, move: { images.swapAt(index, $0) }, remove: { images.remove(at: index) })
                }
            }
            Section {
                Text("Each image becomes one page at its own size. JPEGs are embedded unchanged; other formats are embedded losslessly, so quality is never reduced.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ActionSection(label: "Create PDF…", enabled: !images.isEmpty, job: job, action: create)
        }
    }

    private func add(_ urls: [URL]) {
        for url in urls {
            if conforms(url, to: .image), !images.contains(url) { images.append(url) }
            else if !conforms(url, to: .image) { Alerts.error(PaperKitError.unsupportedImage(url.lastPathComponent)) }
        }
    }

    private func create() {
        let images = images
        guard let url = Panels.savePDF(suggested: "Images.pdf", sources: images) else { return }
        let total = images.reduce(0) { $0 + Output.fileSize($1) }
        job.run("Converting") { progress in
            let data = try ImageConverter.pdf(from: images, progress: progress)
            try Output.write(data, to: url)
            return [ResultLine(text: "Saved \(url.lastPathComponent): \(images.count) pages. Images \(Output.format(total)) → \(Output.format(Int64(data.count)))", url: url)]
        }
    }
}

// MARK: - Export as images

struct ExportImagesView: View {
    @State private var inputs = PDFInputs(multiple: true)
    @State private var job = Job()
    @State private var format = ImageFormat.png
    @State private var dpi = 150
    @State private var quality = 0.85
    @State private var pageText = ""

    var body: some View {
        ToolPage(tool: .exportImages) {
            PDFInputSection(inputs: inputs)
            Section("Output") {
                Picker("Format", selection: $format) {
                    Text("PNG (lossless)").tag(ImageFormat.png)
                    Text("JPEG (smaller files)").tag(ImageFormat.jpeg)
                }
                Picker("Resolution", selection: $dpi) {
                    Text("72 dpi (screen)").tag(72)
                    Text("150 dpi").tag(150)
                    Text("300 dpi (print)").tag(300)
                    Text("600 dpi").tag(600)
                }
                if format == .jpeg {
                    LabeledContent("JPEG quality: \(Int(quality * 100))%") { Slider(value: $quality, in: 0.3...1) }
                }
                TextField("Pages", text: $pageText, prompt: Text("All pages, or e.g. 1-3, 8"))
            }
            ActionSection(label: "Export to Folder…", enabled: !inputs.items.isEmpty, job: job, action: export)
        }
    }

    private func export() {
        let items = inputs.items, format = format, dpi = CGFloat(dpi), quality = quality, pageText = pageText
        guard let folder = Panels.chooseFolder(near: items.first?.url) else { return }
        job.run("Exporting") { progress in
            var lines: [ResultLine] = []
            for (i, input) in items.enumerated() {
                do {
                    let pages = pageText.trimmingCharacters(in: .whitespaces).isEmpty
                        ? Array(0..<input.doc.pageCount)
                        : try PageOps.parseRanges(pageText, pageCount: input.doc.pageCount).flatMap { Array($0) }
                    let urls = try Render.exportImages(input.doc, pages: pages, format: format, dpi: dpi, jpegQuality: quality,
                                                       baseName: input.baseName, folder: folder) { done, total in
                        progress(Int((Double(i) + Double(done) / Double(total)) * 1000), items.count * 1000)
                    }
                    let size = urls.reduce(0) { $0 + Output.fileSize($1) }
                    lines.append(ResultLine(text: "\(input.name): \(urls.count) images, \(Output.format(size)) (PDF \(Output.format(input.bytes)))", url: urls.first))
                } catch PaperKitError.cancelled {
                    throw PaperKitError.cancelled
                } catch {
                    lines.append(ResultLine(text: "\(input.name): \(error.localizedDescription)", ok: false))
                }
            }
            return lines
        }
    }
}

// MARK: - Watermark

struct WatermarkView: View {
    enum Kind: String, CaseIterable { case text = "Text", image = "Image" }
    @State private var inputs = PDFInputs(multiple: true)
    @State private var job = Job()
    @State private var kind = Kind.text
    @State private var text = "CONFIDENTIAL"
    @State private var imageURL: URL?
    @State private var opacity = 0.25
    @State private var fontSize = 60.0
    @State private var imageScale = 0.5
    @State private var angle = 45.0

    private var options: WatermarkOptions? {
        let content: WatermarkOptions.Content
        switch kind {
        case .text:
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            content = .text(text)
        case .image:
            guard let imageURL else { return nil }
            content = .image(imageURL)
        }
        var options = WatermarkOptions(content: content)
        options.opacity = opacity
        options.fontSize = fontSize
        options.imageScale = imageScale
        options.angle = angle
        return options
    }

    var body: some View {
        ToolPage(tool: .watermark) {
            PDFInputSection(inputs: inputs)
            Section("Watermark") {
                Picker("Type", selection: $kind) { ForEach(Kind.allCases, id: \.self) { Text($0.rawValue) } }
                    .pickerStyle(.segmented)
                if kind == .text {
                    TextField("Text", text: $text)
                    LabeledContent("Size: \(Int(fontSize)) pt") { Slider(value: $fontSize, in: 12...200) }
                } else {
                    LabeledContent("Image") {
                        HStack {
                            Text(imageURL?.lastPathComponent ?? "None chosen").foregroundStyle(.secondary)
                            Button("Choose Image…") { imageURL = Panels.openFiles([.image], multiple: false).first ?? imageURL }
                        }
                    }
                    LabeledContent("Width: \(Int(imageScale * 100))% of page") { Slider(value: $imageScale, in: 0.1...1) }
                }
                LabeledContent("Opacity: \(Int(opacity * 100))%") { Slider(value: $opacity, in: 0.05...1) }
                LabeledContent("Angle: \(Int(angle))°") { Slider(value: $angle, in: -90...90, step: 15) }
            }
            WarningsSection(warnings: inputs.warnings(.redrawn))
            ActionSection(label: inputs.items.count > 1 ? "Apply & Save to Folder…" : "Apply & Save…",
                          enabled: !inputs.items.isEmpty && options != nil, job: job) {
                guard let options else { return }
                runBatch(inputs.items, suffix: "watermarked", title: "Watermarking", job: job) { input, progress in
                    (try Stamp.watermark(input.doc, options, progress: progress), nil)
                }
            }
        }
    }
}

// MARK: - Page numbers

struct PageNumbersView: View {
    @State private var inputs = PDFInputs(multiple: true)
    @State private var job = Job()
    @State private var options = PageNumberOptions()

    var body: some View {
        ToolPage(tool: .pageNumbers) {
            PDFInputSection(inputs: inputs)
            Section("Numbering") {
                TextField("Format", text: $options.format, prompt: Text("{n}"))
                Text("{n} is the page number and {total} the last number. First page will read “\(options.label(forPageIndex: 0, pageCount: inputs.first?.doc.pageCount ?? 1))”.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Position", selection: $options.position) {
                    ForEach(PageNumberPosition.allCases, id: \.self) { Text($0.rawValue) }
                }
                Stepper("Start at \(options.startAt)", value: $options.startAt, in: 0...100_000)
                Stepper("Font size \(Int(options.fontSize)) pt", value: $options.fontSize, in: 6...48)
            }
            WarningsSection(warnings: inputs.warnings(.redrawn))
            ActionSection(label: inputs.items.count > 1 ? "Add & Save to Folder…" : "Add & Save…",
                          enabled: !inputs.items.isEmpty && options.format.contains("{n}"), job: job) {
                let options = options
                runBatch(inputs.items, suffix: "numbered", title: "Numbering", job: job) { input, progress in
                    (try Stamp.pageNumbers(input.doc, options, progress: progress), nil)
                }
            }
        }
    }
}

// MARK: - Reduce size

struct CompressView: View {
    enum Preset: String, CaseIterable, Identifiable {
        case high, balanced, smallest, rasterize
        var id: String { rawValue }

        var title: String {
            switch self {
            case .high: "Compress images: high quality (JPEG 80%, up to 300 dpi)"
            case .balanced: "Compress images: balanced (JPEG 60%, up to 150 dpi)"
            case .smallest: "Compress images: smallest (JPEG 40%, up to 96 dpi)"
            case .rasterize: "Rasterize pages: every page becomes an image (150 dpi, JPEG 60%)"
            }
        }

        var detail: String {
            switch self {
            case .high, .balanced, .smallest:
                "Genuine compression: photos and other images inside the PDF are re-encoded as JPEG (lossy) and downsampled if larger than the limit. Text, vector graphics, links and forms are kept as they are. PDFs that are mostly text may not get smaller."
            case .rasterize:
                "Rasterization, not compression: each page is replaced by a picture of itself. Text can no longer be selected, searched or read by screen readers, and links, forms and bookmarks are removed. Mainly useful for scanned documents."
            }
        }

        var mode: CompressionMode {
            switch self {
            case .high: .reencodeImages(quality: 0.8, maxDPI: 300)
            case .balanced: .reencodeImages(quality: 0.6, maxDPI: 150)
            case .smallest: .reencodeImages(quality: 0.4, maxDPI: 96)
            case .rasterize: .rasterize(dpi: 150, quality: 0.6)
            }
        }
    }

    @State private var inputs = PDFInputs(multiple: true)
    @State private var job = Job()
    @State private var preset = Preset.balanced

    var body: some View {
        ToolPage(tool: .compress) {
            PDFInputSection(inputs: inputs)
            Section("Method") {
                Picker("Method", selection: $preset) {
                    ForEach(Preset.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Label(preset.detail, systemImage: preset == .rasterize ? "exclamationmark.triangle" : "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
                Text("The result is saved only if it is actually smaller than the original.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            WarningsSection(warnings: inputs.warnings(preset.mode.outputKind))
            ActionSection(label: inputs.items.count > 1 ? "Reduce & Save to Folder…" : "Reduce & Save…",
                          enabled: !inputs.items.isEmpty, job: job) {
                let mode = preset.mode
                runBatch(inputs.items, suffix: "smaller", title: "Reducing", job: job) { input, progress in
                    let result = try Compressor.compress(input.doc, originalBytes: input.bytes, mode: mode, progress: progress)
                    return (result.data, "\(input.name): \(result.report.summary)")
                }
            }
        }
    }
}

// MARK: - Metadata

struct MetadataView: View {
    @State private var inputs = PDFInputs(multiple: false)

    var body: some View {
        ToolPage(tool: .metadata) {
            PDFInputSection(inputs: inputs)
            if let item = inputs.first {
                let info = DocumentInfo(item.doc)
                Section("Document") {
                    row("Title", info.title)
                    row("Author", info.author)
                    row("Subject", info.subject)
                    row("Keywords", info.keywords.isEmpty ? nil : info.keywords.joined(separator: ", "))
                    row("Created by", info.creator)
                    row("Produced by", info.producer)
                    row("Created", info.creationDate?.formatted(date: .long, time: .shortened))
                    row("Modified", info.modificationDate?.formatted(date: .long, time: .shortened))
                }
                Section("File") {
                    row("File size", Output.format(item.bytes))
                    row("Pages", String(info.pageCount))
                    row("PDF version", info.version)
                    row("First page size", pageSize(info.firstPageSize))
                }
                Section("Security") {
                    row("Encrypted", info.isEncrypted ? "Yes" : "No")
                    row("Copying text", info.allowsCopying ? "Allowed" : "Restricted")
                    row("Printing", info.allowsPrinting ? "Allowed" : "Restricted")
                    row("Digital signatures", info.features.hasSignatures ? "Yes — editing will invalidate them" : "None found")
                }
                Section("Features") {
                    row("Form fields", info.features.hasFormFields ? "Yes" : "No")
                    row("Annotations", info.features.hasAnnotations ? "Yes" : "No")
                    row("Links", info.features.hasLinks ? "Yes" : "No")
                    row("Bookmarks", info.features.hasOutline ? "Yes" : "No")
                }
            }
        }
    }

    private func row(_ label: String, _ value: String?) -> some View {
        LabeledContent(label) { Text(value ?? "—").textSelection(.enabled) }
    }

    private func pageSize(_ size: CGSize) -> String {
        let inches = { (v: CGFloat) in Double(v / 72).formatted(.number.precision(.fractionLength(0...2))) }
        let mm = { (v: CGFloat) in Int((v / 72 * 25.4).rounded()) }
        return "\(Int(size.width)) × \(Int(size.height)) pt (\(inches(size.width)) × \(inches(size.height)) in, \(mm(size.width)) × \(mm(size.height)) mm)"
    }
}
