import PDFKit
import PaperKitCore
import SwiftUI

/// A page in the working copy, with a stable identity for SwiftUI and drag-and-drop.
struct PageItem: Identifiable {
    let id = UUID()
    let page: PDFPage
}

/// Edits a private working copy; the original file is only touched if the user saves over it and confirms.
struct OrganizerView: View {
    let isActive: Bool
    @State private var source: LoadedPDF?
    @State private var working: PDFDocument?
    @State private var pages: [PageItem] = []
    @State private var selection = Set<UUID>()
    @State private var edited = false
    @State private var revision = 0 // bumps on any change so thumbnails and preview refresh
    @State private var preview = PDFViewProxy()
    @State private var job = Job()

    var body: some View {
        Group {
            if let working, let source {
                let editor = HSplitView {
                    VStack(spacing: 0) {
                        thumbnails
                        Divider()
                        statusBar(source)
                    }
                    .frame(minWidth: 300, idealWidth: 420)
                    PDFPreview(document: working, proxy: preview, revision: revision)
                        .frame(minWidth: 320)
                }
                // While hidden behind another tool, set no title so it cannot leak into the window.
                if isActive { editor.navigationTitle(source.name) } else { editor }
            } else if isActive {
                ToolPage(tool: .organize) {
                    Section {
                        DropZone(types: [.pdf], multiple: false, prompt: "Drop a PDF here to organize its pages") { open($0) }
                    }
                }
            }
        }
        .toolbar { if isActive, working != nil { toolbarItems } }
    }

    private var thumbnails: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12)], spacing: 14) {
                ForEach(Array(pages.enumerated()), id: \.element.id) { index, item in
                    ThumbnailCell(page: item.page, number: index + 1, selected: selection.contains(item.id), revision: revision)
                        .onTapGesture { select(item, index: index) }
                        .draggable(item.id.uuidString)
                        .dropDestination(for: String.self) { ids, _ in
                            guard let id = ids.first, let from = pages.firstIndex(where: { $0.id.uuidString == id }) else { return false }
                            move(from: from, to: index)
                            return true
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(selection.contains(item.id) ? [.isSelected, .isButton] : .isButton)
                        .accessibilityLabel("Page \(index + 1)")
                        .accessibilityAction { select(item, index: index) }
                }
            }
            .padding(14)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    private func statusBar(_ source: LoadedPDF) -> some View {
        HStack {
            Text("\(pages.count) pages · \(selection.count) selected · original \(Output.format(source.bytes))")
            Spacer()
            if job.isRunning { ProgressView(value: job.progress ?? 0).frame(width: 120) }
            if let line = job.results.first {
                Button(line.text) { if let url = line.url { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                    .buttonStyle(.link).lineLimit(1)
            }
            if let error = job.error { Text(error).foregroundStyle(.red).lineLimit(1) }
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    @ToolbarContentBuilder private var toolbarItems: some ToolbarContent {
        ToolbarItemGroup {
            Button { rotate(-90) } label: { Label("Rotate Left", systemImage: "rotate.left") }
                .disabled(selection.isEmpty).help("Rotate selected pages left")
            Button { rotate(90) } label: { Label("Rotate Right", systemImage: "rotate.right") }
                .disabled(selection.isEmpty).help("Rotate selected pages right")
            Button(action: removeSelected) { Label("Remove", systemImage: "trash") }
                .disabled(selection.isEmpty).help("Remove selected pages")
                .keyboardShortcut(.delete, modifiers: [])
            Divider()
            Button { preview.view?.zoomOut(nil) } label: { Label("Zoom Out", systemImage: "minus.magnifyingglass") }
            Button { preview.view?.autoScales = true } label: { Label("Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }
            Button { preview.view?.zoomIn(nil) } label: { Label("Zoom In", systemImage: "plus.magnifyingglass") }
            Divider()
            Button(action: extractSelected) { Label("Extract Selected…", systemImage: "doc.badge.plus") }
                .disabled(selection.isEmpty || job.isRunning).help("Save the selected pages as a new PDF")
            Button(action: save) { Label("Save As…", systemImage: "square.and.arrow.down") }
                .disabled(job.isRunning).help("Save the edited PDF")
            Button(action: close) { Label("Close", systemImage: "xmark") }
        }
    }

    // MARK: actions

    private func open(_ urls: [URL]) {
        guard let url = urls.first else { return }
        guard conforms(url, to: .pdf) else { return Alerts.error(PaperKitError.unreadable(url.lastPathComponent)) }
        guard let loaded = PDFInputs.load(url) else { return }
        do {
            let copy = try loaded.freshCopy()
            source = loaded
            working = copy
            pages = (0..<copy.pageCount).compactMap { copy.page(at: $0).map(PageItem.init) }
            selection = []
            edited = false
        } catch { Alerts.error(error) }
    }

    private func select(_ item: PageItem, index: Int) {
        if NSEvent.modifierFlags.contains(.command) {
            if selection.remove(item.id) == nil { selection.insert(item.id) }
        } else if NSEvent.modifierFlags.contains(.shift), let anchor = pages.firstIndex(where: { selection.contains($0.id) }) {
            selection.formUnion(pages[min(anchor, index)...max(anchor, index)].map(\.id))
        } else {
            selection = [item.id]
        }
        preview.view?.go(to: item.page)
    }

    private var selectedIndexes: [Int] {
        pages.indices.filter { selection.contains(pages[$0].id) }
    }

    private func changed() {
        edited = true
        revision += 1
    }

    private func move(from: Int, to: Int) {
        guard let working, from != to else { return }
        PageOps.move(working, from: from, to: to)
        pages.insert(pages.remove(at: from), at: to)
        changed()
    }

    private func rotate(_ degrees: Int) {
        guard let working else { return }
        PageOps.rotate(working, pages: selectedIndexes, by: degrees)
        changed()
    }

    private func removeSelected() {
        guard let working else { return }
        do {
            try PageOps.remove(working, pages: selectedIndexes)
            pages.removeAll { selection.contains($0.id) }
            selection = []
            changed()
        } catch { Alerts.error(error) }
    }

    private func extractSelected() {
        guard let working, let source else { return }
        let indexes = selectedIndexes
        guard confirmWarnings(.newDocument),
              let url = Panels.savePDF(suggested: "\(source.baseName)-extract.pdf", sources: [source.url]) else { return }
        job.run("Extracting") { progress in
            let data = try Output.data(of: try PageOps.extract(working, pages: indexes, progress: progress))
            try Output.write(data, to: url)
            return [ResultLine(text: "Saved \(url.lastPathComponent) (\(indexes.count) pages, \(Output.format(Int64(data.count))))", url: url)]
        }
    }

    private func save() {
        guard let working, let source else { return }
        guard confirmWarnings(.editedInPlace),
              let url = Panels.savePDF(suggested: "\(source.baseName)-edited.pdf", sources: [source.url]) else { return }
        job.run("Saving", onSuccess: { edited = false }) { _ in
            let data = try Output.data(of: working)
            try Output.write(data, to: url)
            return [ResultLine(text: "Saved \(url.lastPathComponent): \(Output.format(source.bytes)) → \(Output.format(Int64(data.count)))", url: url)]
        }
    }

    private func close() {
        if edited, !Alerts.confirm("Close without saving?", "Your page changes will be discarded. The original file is unchanged.", action: "Discard Changes") {
            return
        }
        source = nil
        working = nil
        pages = []
        job = Job()
    }

    /// Shows feature-loss warnings (if any) and lets the user back out.
    private func confirmWarnings(_ kind: OutputKind) -> Bool {
        guard let source else { return false }
        let list = warnings(for: kind, features: source.features)
        return list.isEmpty || Alerts.confirm("Before you save", list.joined(separator: "\n\n"), action: "Continue")
    }
}

struct ThumbnailCell: View {
    let page: PDFPage
    let number: Int
    let selected: Bool
    let revision: Int
    @State private var image: NSImage?

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().scaledToFit()
                        .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 120, height: 150)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.25) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
            Text("\(number)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        // Rendered lazily: only cells on screen exist, which keeps very long documents responsive.
        .task(id: "\(page.rotation)-\(revision)") {
            image = page.thumbnail(of: CGSize(width: 240, height: 300), for: .cropBox)
        }
    }
}

/// Lets toolbar buttons reach the AppKit PDFView for zoom and navigation.
final class PDFViewProxy {
    weak var view: PDFView?
}

struct PDFPreview: NSViewRepresentable {
    let document: PDFDocument
    let proxy: PDFViewProxy
    let revision: Int

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.backgroundColor = .underPageBackgroundColor
        view.document = document
        proxy.view = view
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        guard context.coordinator.revision != revision else { return }
        context.coordinator.revision = revision
        // Page order or rotation changed: reload while keeping the current page.
        let current = view.currentPage
        view.document = nil
        view.document = document
        if let current, current.document === document { view.go(to: current) }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var revision = 0 }
}
