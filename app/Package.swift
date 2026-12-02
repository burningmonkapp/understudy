// swift-tools-version:5.9
// Understudy.app: the windows. The engine is the UnderstudyCore library in the package above.
import PackageDescription

let package = Package(
    name: "UnderstudyApp",
    platforms: [.macOS(.v13)],
    dependencies: [.package(name: "Understudy", path: "..")],
    targets: [
        .executableTarget(
            name: "Understudy",
            dependencies: [.product(name: "UnderstudyCore", package: "Understudy")],
            path: "Sources/Understudy"
        )
    ]
)
