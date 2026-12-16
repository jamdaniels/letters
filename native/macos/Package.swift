// swift-tools-version: 6.0
import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let rustLibDir = "\(packageDir)/../target/release"

let package = Package(
    name: "LettersMac",
    platforms: [
        .macOS("26.0"),
    ],
    products: [
        .executable(name: "LettersCore", targets: ["LettersMac"]),
    ],
    targets: [
        .target(
            name: "CLettersCore",
            path: "Sources/CLettersCore",
            publicHeadersPath: "include"
        ),
        .executableTarget(
            name: "LettersMac",
            dependencies: ["CLettersCore"],
            path: "Sources/LettersMac",
            linkerSettings: [
                .unsafeFlags(["-L\(rustLibDir)", "-lletters_core"]),
            ]
        ),
    ]
)
