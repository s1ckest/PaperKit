// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PaperKit",
    platforms: [.macOS(.v14)],
    targets: [
        // All document processing lives here so it can be tested without the UI.
        .target(name: "PaperKitCore"),
        .executableTarget(name: "PaperKit", dependencies: ["PaperKitCore"]),
        .testTarget(name: "PaperKitCoreTests", dependencies: ["PaperKitCore"]),
    ],
    // PDFKit types are not Sendable; Swift 5 mode keeps background work simple.
    swiftLanguageModes: [.v5]
)
