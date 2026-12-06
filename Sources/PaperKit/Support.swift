import AppKit
import PDFKit
import PaperKitCore
import SwiftUI
import UniformTypeIdentifiers

/// An opened input PDF. The password stays in memory only, so a fresh copy can be reopened.
struct LoadedPDF: Identifiable {
    let id = UUID()
    let url: URL
    let password: String?
    let doc: PDFDocument
    let bytes: Int64
    let features: DocumentFeatures

    var name: String { url.lastPathComponent }
    var baseName: String { url.deletingPathExtension().lastPathComponent }
    func freshCopy() throws -> PDFDocument { try PDFLoader.open(url, password: password) }
}

// MARK: - Alerts and panels

@MainActor enum Alerts {
    static func error(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = error.localizedDescription
        alert.runModal()
    }

    /// Return/Enter triggers Cancel, so a destructive action always needs a deliberate click.
    static func confirm(_ title: String, _ detail: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = title
        alert.informativeText = detail
        let confirm = alert.addButton(withTitle: action)
        confirm.hasDestructiveAction = true
        confirm.keyEquivalent = ""
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func password(for name: String, retry: Bool) -> String? {
        let alert = NSAlert()
        alert.messageText = retry ? "Incorrect password for “\(name)”" : "“\(name)” is password-protected"
        alert.informativeText = "Enter the password to open it. The password is used only on this Mac and is not saved."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Open")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }
}

@MainActor enum Panels {
    /// Asks where to save one PDF. NSSavePanel already confirms replacing an existing file;
    /// replacing one of the inputs gets a second, explicit warning.
    static func savePDF(suggested: String, sources: [URL]) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = suggested
        panel.canCreateDirectories = true
        panel.directoryURL = sources.first?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        if sources.contains(where: { $0.standardizedFileURL == url.standardizedFileURL }) {
            guard Alerts.confirm("Replace the original “\(url.lastPathComponent)”?",
                                 "The original file will be permanently replaced by the result. This cannot be undone.",
                                 action: "Replace Original") else { return nil }
        }
        return url
    }

    /// Asks for an output folder. Files written there always get new, unused names.
    static func chooseFolder(near source: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Here"
        panel.message = "Choose a folder for the results. Existing files are never replaced."
        panel.directoryURL = source?.deletingLastPathComponent()
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func openFiles(_ types: [UTType], multiple: Bool) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = multiple
        return panel.runModal() == .OK ? panel.urls : []
    }
}

func conforms(_ url: URL, to type: UTType) -> Bool {
    UTType(filenameExtension: url.pathExtension)?.conforms(to: type) ?? false
}

// MARK: - Inputs

@Observable @MainActor final class PDFInputs {
    var items: [LoadedPDF] = []
    let multiple: Bool
    init(multiple: Bool) { self.multiple = multiple }

    var first: LoadedPDF? { items.first }
    var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

    func add(_ urls: [URL]) {
        for url in urls {
            guard conforms(url, to: .pdf) else {
                Alerts.error(PaperKitError.unreadable(url.lastPathComponent))
                continue
            }
            guard let loaded = Self.load(url) else { continue }
            if multiple { items.append(loaded) } else { items = [loaded]; return }
        }
    }

    /// Opens a PDF, asking for a password if needed; reports corrupt or empty files.
    static func load(_ url: URL) -> LoadedPDF? {
        var password: String?
        var retry = false
        while true {
            do {
                let doc = try PDFLoader.open(url, password: password)
                return LoadedPDF(url: url, password: password, doc: doc, bytes: Output.fileSize(url), features: DocumentFeatures(doc))
            } catch let error as PaperKitError where error == .encrypted(url.lastPathComponent) || error == .wrongPassword {
                guard let entered = Alerts.password(for: url.lastPathComponent, retry: retry) else { return nil }
                password = entered
                retry = true
            } catch {
                Alerts.error(error)
                return nil
            }
        }
    }

    func warnings(_ kind: OutputKind) -> [String] {
        var seen = Set<String>()
        return items.flatMap { item in
            warnings(for: kind, features: item.features).map { items.count > 1 ? "\(item.name): \($0)" : $0 }
        }.filter { seen.insert($0).inserted }
    }

    private func warnings(for kind: OutputKind, features: DocumentFeatures) -> [String] {
        PaperKitCore.warnings(for: kind, features: features)
    }
}

/// Drop zone + file list for PDF inputs.
struct PDFInputSection: View {
    @Bindable var inputs: PDFInputs
    var reorderable = false

    var body: some View {
        Section(inputs.multiple ? "PDF files" : "PDF file") {
            DropZone(types: [.pdf], multiple: inputs.multiple, prompt: inputs.multiple ? "Drop PDFs here" : "Drop a PDF here") {
                inputs.add($0)
            }
            ForEach(Array(inputs.items.enumerated()), id: \.element.id) { index, item in
                FileRow(name: item.name, detail: "\(item.doc.pageCount) pages · \(Output.format(item.bytes))",
                        index: index, count: inputs.items.count, reorderable: reorderable,
                        move: { inputs.items.swapAt(index, $0) }, remove: { inputs.items.remove(at: index) })
            }
        }
    }
}

struct DropZone: View {
    let types: [UTType]
    let multiple: Bool
    let prompt: String
    let onURLs: ([URL]) -> Void
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "arrow.down.doc").font(.system(size: 26)).foregroundStyle(.secondary)
            Text(prompt).foregroundStyle(.secondary)
            Button(multiple ? "Choose Files…" : "Choose File…") { onURLs(Panels.openFiles(types, multiple: multiple)) }
        }
        .frame(maxWidth: .infinity, minHeight: 110)
        .background(RoundedRectangle(cornerRadius: 10).fill(targeted ? Color.accentColor.opacity(0.12) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [6]))
            .foregroundStyle(targeted ? Color.accentColor : .secondary.opacity(0.5)))
        .dropDestination(for: URL.self) { urls, _ in
            // Deferred so the drag finishes before a password or error prompt opens.
            DispatchQueue.main.async { onURLs(multiple ? urls : Array(urls.prefix(1))) }
            return true
        } isTargeted: { targeted = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(prompt)
    }
}

struct FileRow: View {
    let name: String
    let detail: String
    let index: Int
    let count: Int
    let reorderable: Bool
    let move: (Int) -> Void
    let remove: () -> Void

    var body: some View {
        HStack {
            Image(systemName: "doc.richtext").foregroundStyle(.secondary)
            VStack(alignment: .leading) {
                Text(name).lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if reorderable {
                Button { move(index - 1) } label: { Image(systemName: "arrow.up") }
                    .disabled(index == 0).accessibilityLabel("Move \(name) up")
                Button { move(index + 1) } label: { Image(systemName: "arrow.down") }
                    .disabled(index == count - 1).accessibilityLabel("Move \(name) down")
            }
            Button(action: remove) { Image(systemName: "xmark.circle.fill") }
                .accessibilityLabel("Remove \(name)")
        }
        .buttonStyle(.borderless)
    }
}

struct WarningsSection: View {
    let warnings: [String]
    var body: some View {
        if !warnings.isEmpty {
            Section("Before you save") {
                ForEach(warnings, id: \.self) { text in
                    Label(text, systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                }
            }
        }
    }
}

// MARK: - Background jobs

struct ResultLine: Identifiable {
    let id = UUID()
    let text: String
    var url: URL?
    var ok = true
}

/// Runs document work off the main thread with progress and cancellation.
@Observable @MainActor final class Job {
    var isRunning = false
    var progress: Double?
    var title = ""
    var results: [ResultLine] = []
    var error: String?
    private var task: Task<[ResultLine], Error>?

    func run(_ title: String, onSuccess: (() -> Void)? = nil, _ work: @escaping (@escaping ProgressHandler) throws -> [ResultLine]) {
        self.title = title
        isRunning = true
        progress = nil
        error = nil
        results = []
        let task = Task.detached(priority: .userInitiated) {
            try work { done, total in
                Task { @MainActor in self.progress = Double(done) / Double(max(total, 1)) }
            }
        }
        self.task = task
        Task {
            do {
                results = try await task.value
                onSuccess?()
            } catch PaperKitError.cancelled {
                error = "Cancelled. Files already finished were kept; nothing was half-written."
            } catch { self.error = error.localizedDescription }
            isRunning = false
        }
    }

    func cancel() { task?.cancel() }
}

struct ActionSection: View {
    let label: String
    let enabled: Bool
    let job: Job
    let action: () -> Void

    var body: some View {
        Section {
            HStack {
                Button(label, action: action)
                    .buttonStyle(.borderedProminent)
                    .disabled(!enabled || job.isRunning)
                    .keyboardShortcut(.defaultAction)
                Spacer()
                if job.isRunning {
                    if let progress = job.progress {
                        ProgressView(value: progress).frame(width: 160)
                        Text("\(Int(progress * 100))%").monospacedDigit().foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.small)
                        Text(job.title).foregroundStyle(.secondary)
                    }
                    Button("Cancel") { job.cancel() }
                }
            }
            if let error = job.error {
                Label(error, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
            }
            ForEach(job.results) { line in
                HStack {
                    Label(line.text, systemImage: line.ok ? "checkmark.circle.fill" : "info.circle.fill")
                        .foregroundStyle(line.ok ? Color.primary : Color.orange)
                        .textSelection(.enabled)
                    Spacer()
                    if let url = line.url {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            .buttonStyle(.link)
                    }
                }
            }
        }
    }
}

/// Destination for per-file results: one file → save panel, several → a folder with unique names.
@MainActor func chooseDestinations(for inputs: [LoadedPDF], suffix: String) -> [URL]? {
    if inputs.count == 1, let input = inputs.first {
        return Panels.savePDF(suggested: "\(input.baseName)-\(suffix).pdf", sources: [input.url]).map { [$0] }
    }
    guard let folder = Panels.chooseFolder(near: inputs.first?.url) else { return nil }
    // Names are reserved one by one so two inputs with the same name don't collide.
    var taken = Set<URL>()
    return inputs.map { input in
        var url = Output.derivedURL(from: input.url, suffix: suffix, in: folder)
        var n = 2
        while taken.contains(url) {
            url = Output.derivedURL(from: input.url, suffix: "\(suffix) \(n)", in: folder)
            n += 1
        }
        taken.insert(url)
        return url
    }
}

func sizeLine(_ name: String, from original: Int64, to result: Int64) -> String {
    "\(name): \(Output.format(original)) → \(Output.format(result))"
}

/// Common page layout for a tool.
struct ToolPage<Content: View>: View {
    let tool: Tool
    @ViewBuilder var content: Content

    var body: some View {
        Form {
            Section {
                Text(tool.blurb).foregroundStyle(.secondary)
            } header: {
                Label(tool.title, systemImage: tool.symbol).font(.title2.bold()).padding(.bottom, 4)
            }
            content
        }
        .formStyle(.grouped)
        .navigationTitle(tool.title)
    }
}
