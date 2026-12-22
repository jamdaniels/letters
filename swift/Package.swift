// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Letters",
    platforms: [
        .macOS("26.0"),
    ],
    products: [
        .library(name: "LettersCore", targets: ["LettersCore"]),
        .executable(name: "letters", targets: ["Letters"]),
    ],
    dependencies: [
        .package(url: "https://github.com/PhraseHQ/HighlightKit.git", exact: "0.2.0"),
    ],
    targets: [
        .target(
            name: "LettersCore",
            path: "Sources/LettersCore"
        ),
        .executableTarget(
            name: "Letters",
            dependencies: ["LettersCore", "HighlightKit"],
            path: "Sources/Letters"
        ),
        .testTarget(
            name: "LettersTests",
            dependencies: ["LettersCore"],
            path: "Tests/LettersTests"
        ),
        .testTarget(
            name: "LettersAppTests",
            dependencies: ["Letters"],
            path: "Tests/LettersAppTests"
        ),
    ]
)
