// swift-tools-version: 5.10
import PackageDescription
import Foundation

// Command-line test target. Xcode's Tinglan.xcodeproj uses the iOS slices prepared by Scripts/bootstrap.py.
let runtime = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Vendor/Host").path
let package = Package(
    name: "Tinglan",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TinglanCore", targets: ["TinglanCore"]),
        .executable(name: "MeetingReplay", targets: ["MeetingReplay"])
    ],
    targets: [
        .target(name: "CTinglan", path: "Native", publicHeadersPath: "include",
                cxxSettings: [.unsafeFlags(["-I", runtime+"/include", "-fvisibility=hidden"])],
                linkerSettings: [
                    .unsafeFlags(["-L", runtime+"/lib", "-Xlinker", "-rpath", "-Xlinker", runtime+"/lib"]),
                    .linkedLibrary("onnxruntime"),
                    .linkedLibrary("crypto", .when(platforms: [.linux]))
                ]),
        .target(name: "TinglanCore", dependencies: ["CTinglan"], path: "Core"),
        .executableTarget(name: "MeetingReplay", dependencies: ["TinglanCore"], path: "Replay"),
        .testTarget(name: "TinglanCoreTests", dependencies: ["TinglanCore", "CTinglan"], path: "Tests")
    ], cxxLanguageStandard: .cxx17
)
