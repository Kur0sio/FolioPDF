// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "FolioPDF",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "FolioPDF", path: ".",
            exclude: ["FolioPDF.xcodeproj", "scripts", "Tests", "Info.plist", "README.md", "RELEASING.md", "Resources/Folio.icns"],
            sources: ["Sources/FolioPDF"], resources: [.copy("Resources/QPDF"), .copy("Resources/PhotoEditingTutorial.mp4"), .copy("Resources/PrintedAnswersTutorial.mp4")]
        ),
        .testTarget(name: "FolioPDFTests", dependencies: ["FolioPDF"], resources: [.copy("Fixtures")])
    ]
)
