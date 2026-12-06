import AppKit
import SwiftUI

@main
struct PaperKitApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        WindowGroup("PaperKit") {
            RootView()
                .frame(minWidth: 860, minHeight: 560)
        }
        .defaultSize(width: 1140, height: 760)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (`swift run`) rather than from the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

enum Tool: String, CaseIterable, Identifiable {
    case home, organize, merge, split, imagesToPDF, exportImages, watermark, pageNumbers, compress, metadata

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .organize: "Organize Pages"
        case .merge: "Merge PDFs"
        case .split: "Split PDF"
        case .imagesToPDF: "Images to PDF"
        case .exportImages: "Export as Images"
        case .watermark: "Watermark"
        case .pageNumbers: "Page Numbers"
        case .compress: "Reduce Size"
        case .metadata: "Inspect Metadata"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .organize: "square.grid.3x3"
        case .merge: "doc.on.doc"
        case .split: "scissors"
        case .imagesToPDF: "photo.on.rectangle"
        case .exportImages: "photo"
        case .watermark: "drop"
        case .pageNumbers: "number"
        case .compress: "arrow.down.right.and.arrow.up.left"
        case .metadata: "info.circle"
        }
    }

    var blurb: String {
        switch self {
        case .home: "Private, fast PDF tools. Everything happens on this Mac; documents are never uploaded."
        case .organize: "Preview pages, drag thumbnails to reorder, rotate or remove pages, and extract a selection into a new PDF."
        case .merge: "Combine several PDFs into one, in the order you choose."
        case .split: "Split a PDF into several files by page ranges or every few pages."
        case .imagesToPDF: "Turn photos and other images into a PDF, one image per page, without recompressing them."
        case .exportImages: "Save pages as PNG or JPEG images. Works on several PDFs at once."
        case .watermark: "Stamp text or an image across every page. Works on several PDFs at once."
        case .pageNumbers: "Add page numbers to every page. Works on several PDFs at once."
        case .compress: "Make PDFs smaller by re-encoding their images, or by turning pages into images. Shows the real before and after sizes."
        case .metadata: "See a PDF's title, author, dates, security settings and features such as forms, links and signatures."
        }
    }
}

struct RootView: View {
    @State private var selection: Tool? = .home

    var body: some View {
        NavigationSplitView {
            List(Tool.allCases, selection: $selection) { tool in
                Label(tool.title, systemImage: tool.symbol).tag(tool)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
        } detail: {
            let tool = selection ?? .home
            ZStack {
                // Kept alive while hidden so unsaved page edits survive switching tools.
                OrganizerView(isActive: tool == .organize)
                    .opacity(tool == .organize ? 1 : 0)
                    .allowsHitTesting(tool == .organize)
                    .accessibilityHidden(tool != .organize)
                if tool != .organize {
                    Group {
                        switch tool {
                        case .home: HomeView(selection: $selection)
                        case .merge: MergeView()
                        case .split: SplitView()
                        case .imagesToPDF: ImagesToPDFView()
                        case .exportImages: ExportImagesView()
                        case .watermark: WatermarkView()
                        case .pageNumbers: PageNumbersView()
                        case .compress: CompressView()
                        case .metadata: MetadataView()
                        case .organize: EmptyView()
                        }
                    }
                    .id(tool) // other tools start fresh
                    .background(.background)
                }
            }
        }
    }
}

struct HomeView: View {
    @Binding var selection: Tool?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("PaperKit").font(.largeTitle.bold())
                    Label(Tool.home.blurb, systemImage: "lock.shield").foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 14)], spacing: 14) {
                    ForEach(Tool.allCases.filter { $0 != .home }) { tool in
                        Button { selection = tool } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                Image(systemName: tool.symbol).font(.title2).foregroundStyle(Color.accentColor)
                                Text(tool.title).font(.headline)
                                Text(tool.blurb).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
                            .background(RoundedRectangle(cornerRadius: 12).fill(.background.secondary))
                            .contentShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(tool.blurb)
                    }
                }
            }
            .padding(24)
        }
        .navigationTitle("PaperKit")
    }
}
