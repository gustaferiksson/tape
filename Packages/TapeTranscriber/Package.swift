// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TapeTranscriber",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "tape-transcriber", targets: ["tape-transcriber"]),
    ],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift", exact: "1.1.1"),
        .package(path: "../TapeCore"),
    ],
    targets: [
        .executableTarget(
            name: "tape-transcriber",
            dependencies: [
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
                .product(name: "TapeCore", package: "TapeCore"),
            ]
        ),
    ]
)
