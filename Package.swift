// swift-tools-version:5.9
// UNDERSTUDY — camera media offload, mirror check and reports. A Burning Monk app.
// This package is the engine (UnderstudyCore), the `understudy` command-line tool and the tests.
// It builds on macOS and Linux. The Mac app lives in app/ and depends on this package.
import PackageDescription

let package = Package(
    name: "Understudy",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "UnderstudyCore", targets: ["UnderstudyCore"]),
        .executable(name: "understudy", targets: ["understudy"]),
    ],
    targets: [
        .target(name: "CXXHash", path: "Sources/CXXHash"),
        .target(name: "UnderstudyCore", dependencies: ["CXXHash"], path: "Sources/UnderstudyCore"),
        .executableTarget(name: "understudy", dependencies: ["UnderstudyCore"], path: "Sources/understudy"),
        .testTarget(name: "UnderstudyCoreTests", dependencies: ["UnderstudyCore"], path: "Tests/UnderstudyCoreTests"),
    ]
)
