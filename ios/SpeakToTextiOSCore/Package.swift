// swift-tools-version: 6.0
import Foundation
import PackageDescription

let cltFrameworksPath = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
let cltUsrLibPath = "/Library/Developer/CommandLineTools/Library/Developer/usr/lib"
let env = ProcessInfo.processInfo.environment
let useCLTRpaths = env["CI"] == nil
    && env["GITHUB_ACTIONS"] == nil
    && env["XCODE_VERSION_ACTUAL"] == nil
    && env["DEVELOPER_DIR"] == nil
    && FileManager.default.fileExists(atPath: cltFrameworksPath)

let testSwiftSettings: [SwiftSetting] = useCLTRpaths
    ? [.unsafeFlags(["-F\(cltFrameworksPath)"])]
    : []

let testLinkerSettings: [LinkerSetting] = useCLTRpaths
    ? [
        .unsafeFlags([
            "-F\(cltFrameworksPath)",
            "-Xlinker", "-rpath", "-Xlinker", cltFrameworksPath,
            "-Xlinker", "-rpath", "-Xlinker", cltUsrLibPath
        ])
    ]
    : []

let package = Package(
    name: "SpeakToTextiOSCore",
    platforms: [
        .macOS(.v15),
        .iOS(.v16)
    ],
    products: [
        .library(
            name: "SpeakToTextiOSCore",
            targets: ["SpeakToTextiOSCore"]
        )
    ],
    targets: [
        .target(
            name: "SpeakToTextiOSCore",
            path: "Sources/SpeakToTextiOSCore"
        ),
        .testTarget(
            name: "SpeakToTextiOSCoreTests",
            dependencies: ["SpeakToTextiOSCore"],
            path: "Tests/SpeakToTextiOSCoreTests",
            swiftSettings: testSwiftSettings,
            linkerSettings: testLinkerSettings
        )
    ]
)
