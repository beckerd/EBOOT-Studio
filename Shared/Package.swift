// swift-tools-version: 6.2
import PackageDescription

// The engine both apps share. The Mac app compiles these sources directly from
// its Xcode project. This package builds and tests them on their own, and makes
// the library the Windows app calls.

// Systems without Apple's Compression, Accelerate and CryptoKit use zlib and
// the engine's own versions. EBOOT_PORTABLE=1 does the same on a Mac, to test
// what the Windows app runs.
let onMac = Context.environment["EBOOT_PORTABLE"] == nil ? [] : [Platform.macOS]
let portable = [.windows, .linux] + onMac

let package = Package(
    name: "EBOOTCore",
    platforms: [.macOS(.v26)],
    products: [.library(name: "EBOOTEngine", type: .dynamic, targets: ["EBOOTCore"])],
    targets: [
        .target(name: "CATRAC"),
        .target(name: "CZlib", path: "ThirdParty/zlib", exclude: ["LICENSE", "README.md"]),
        .target(
            name: "EBOOTCore",
            dependencies: ["CATRAC", .target(name: "CZlib", condition: .when(platforms: portable))],
            resources: [.process("Resources")],
            swiftSettings: [.define("EBOOT_PORTABLE", .when(platforms: portable))]
        ),
        .testTarget(
            name: "EBOOTCoreTests", dependencies: ["EBOOTCore"], path: "Tests",
            swiftSettings: [.define("EBOOT_PORTABLE", .when(platforms: portable))]
        ),
    ],
    swiftLanguageModes: [.v5],
    cxxLanguageStandard: .gnucxx20
)
