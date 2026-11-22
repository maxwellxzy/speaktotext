// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SpeakToText",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "SpeakToTextCore",
            targets: ["SpeakToTextCore"]
        ),
        .executable(
            name: "SpeakToText",
            targets: ["SpeakToText"]
        )
    ],
    targets: [
        .target(
            name: "SpeakToTextCore",
            path: "Sources/SpeakToTextCore",
            linkerSettings: [
                .linkedFramework("Network"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("Speech"),
                .linkedFramework("Translation"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Security"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "SpeakToText",
            dependencies: ["SpeakToTextCore"],
            path: "Sources/SpeakToText"
        ),
        .testTarget(
            name: "SpeakToTextTests",
            dependencies: ["SpeakToTextCore"],
            path: "Tests/SpeakToTextTests",
            swiftSettings: [
                .unsafeFlags(["-F", "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"])
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-F", "/Library/Developer/CommandLineTools/Library/Developer/Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", "/Library/Developer/CommandLineTools/Library/Developer/Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", "/Library/Developer/CommandLineTools/Library/Developer/usr/lib"
                ])
            ]
        )
    ]
)
