// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Letters",
    platforms: [
        .macOS("26.0"),
    ],
    products: [
        .executable(name: "letters", targets: ["Letters"]),
        .executable(name: "LettersDiagrams", targets: ["LettersDiagrams"]),
    ],
    dependencies: [
        .package(url: "https://github.com/PhraseHQ/HighlightKit.git", exact: "0.2.0"),
        .package(url: "https://github.com/PhraseHQ/SwaTex.git", exact: "0.6.0"),
        .package(url: "https://github.com/2389-research/MermaidKit.git", exact: "2.13.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.11.1"),
    ],
    targets: [
        .target(
            name: "LettersCore",
            path: "Sources/LettersCore"
        ),
        .executableTarget(
            name: "Letters",
            dependencies: [
                "LettersCore", "HighlightKit",
                .product(name: "SwaTexRender", package: "SwaTex"),
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/Letters",
            linkerSettings: [
                // Contents/Frameworks, from the app and from the Quick Look extension, which is the same program.
                .unsafeFlags([
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../../../../Frameworks",
                ]),
            ]
        ),
        .executableTarget(
            name: "LettersDiagrams",
            dependencies: ["LettersCore", .product(name: "MermaidRender", package: "MermaidKit")],
            path: "Sources/LettersDiagrams"
        ),
        .testTarget(
            name: "LettersTests",
            dependencies: ["LettersCore"],
            path: "Tests/LettersTests"
        ),
        .testTarget(
            name: "LettersAppTests",
            dependencies: ["Letters", "LettersDiagrams"],
            path: "Tests/LettersAppTests"
        ),
    ]
)
