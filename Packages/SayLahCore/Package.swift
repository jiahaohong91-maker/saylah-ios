// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SayLahCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "SayLahCore", targets: ["SayLahCore"])
    ],
    targets: [
        .target(name: "SayLahCore"),
        // A command-line tool that runs real recordings through the engine
        // (see .github/workflows/accent-test.yml). Not part of the app.
        .executableTarget(name: "AccentCheck", dependencies: ["SayLahCore"]),
        // Runs recordings through the app's own live-text code against
        // Google's real streaming service (see .github/workflows/ci.yml). Needs a Mac.
        .executableTarget(name: "LiveCheck", dependencies: ["SayLahCore"]),
        .testTarget(name: "SayLahCoreTests", dependencies: ["SayLahCore"])
    ]
)
