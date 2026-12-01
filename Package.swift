// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AppleNotesStore", platforms: [.macOS(.v13)],
    products: [
        .library(name: "AppleNotesStore", targets: ["AppleNotesStore"]),
        .executable(name: "apple-notes", targets: ["AppleNotesCLI"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.33.3"),
        .package(url: "https://github.com/1024jp/GzipSwift", from: "6.1.0"),
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0")
    ],
    targets: [
        // Reads Apple Notes' database: lists notes and converts their protobuf content to Markdown.
        .target(
            name: "AppleNotesStore",
            dependencies: [
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
                .product(name: "Gzip", package: "GzipSwift")
            ]),
        // The `apple-notes` command: list, show and export.
        .executableTarget(
            name: "AppleNotesCLI",
            dependencies: [
                "AppleNotesStore", .product(name: "ArgumentParser", package: "swift-argument-parser")
            ]),
        // Notes Export: the menu bar app. `sh scripts/build-app.sh` makes the .app bundle.
        .executableTarget(name: "NotesExportApp", dependencies: ["AppleNotesStore"]),
        .testTarget(
            name: "AppleNotesStoreTests",
            dependencies: ["AppleNotesStore", "NotesExportApp", .product(name: "Gzip", package: "GzipSwift")])
    ])
