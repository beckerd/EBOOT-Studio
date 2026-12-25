// swift-tools-version: 6.2
import PackageDescription

// The engine both apps share. The Mac app compiles these sources directly from
// its Xcode project; this package builds and tests them on their own.
let package = Package(
    name: "EBOOTCore",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "CATRAC"),
        .target(name: "EBOOTCore", dependencies: ["CATRAC"], resources: [.process("Resources")]),
        .testTarget(name: "EBOOTCoreTests", dependencies: ["EBOOTCore"], path: "Tests"),
    ],
    swiftLanguageModes: [.v5],
    cxxLanguageStandard: .gnucxx20
)
