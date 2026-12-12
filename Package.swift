// swift-tools-version: 5.9
import PackageDescription

let package = Package(name: "AppsWatch", platforms: [.macOS(.v14)], products: [
    .executable(name: "AppsWatch", targets: ["AppsWatch"]),
    .executable(name: "appwatch", targets: ["WatchCLI"])
], targets: [
    .target(name: "WatchCore"),
    .target(
        name: "WatchUpdater",
        publicHeadersPath: "include",
        linkerSettings: [
            .linkedFramework("AppKit")
        ]
    ),
    .executableTarget(name: "WatchCLI", dependencies: ["WatchCore"]),
    .executableTarget(name: "AppsWatch", dependencies: ["WatchCore", "WatchUpdater"])
])
