// swift-tools-version: 6.0
import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
// SHERPA_VENDOR_DIR lets build_app.sh point an x86_64 build at x64 dylibs.
let sherpaVendor = ProcessInfo.processInfo.environment["SHERPA_VENDOR_DIR"] ?? "\(packageDir)/Vendor/sherpa-onnx"
let sherpaInclude = "\(sherpaVendor)/include"
let sherpaLib = "\(sherpaVendor)/lib"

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
            name: "CSherpaOnnx",
            path: "Sources/CSherpaOnnx",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I\(sherpaInclude)"])
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-L\(sherpaLib)",
                    "-lsherpa-onnx-c-api"
                ])
            ]
        ),
        .target(
            name: "SpeakToTextCore",
            dependencies: ["CSherpaOnnx"],
            path: "Sources/SpeakToTextCore",
            swiftSettings: [
                .unsafeFlags(["-I\(sherpaInclude)"])
            ],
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
                .linkedFramework("AppKit"),
                .unsafeFlags([
                    "-L\(sherpaLib)",
                    "-lsherpa-onnx-c-api",
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", sherpaLib
                ])
            ]
        ),
        .executableTarget(
            name: "SpeakToText",
            dependencies: ["SpeakToTextCore"],
            path: "Sources/SpeakToText",
            swiftSettings: [
                .unsafeFlags(["-I\(sherpaInclude)"])
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"
                ])
            ]
        ),
        .testTarget(
            name: "SpeakToTextTests",
            dependencies: ["SpeakToTextCore"],
            path: "Tests/SpeakToTextTests",
            swiftSettings: [
                .unsafeFlags([
                    "-F/Library/Developer/CommandLineTools/Library/Developer/Frameworks",
                    "-I\(sherpaInclude)"
                ])
            ],
            linkerSettings: [
                .unsafeFlags([
                    "-F/Library/Developer/CommandLineTools/Library/Developer/Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", "/Library/Developer/CommandLineTools/Library/Developer/Frameworks",
                    "-Xlinker", "-rpath", "-Xlinker", "/Library/Developer/CommandLineTools/Library/Developer/usr/lib",
                    "-Xlinker", "-rpath", "-Xlinker", sherpaLib
                ])
            ]
        )
    ]
)
