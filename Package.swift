// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SpaceSurf",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SpaceSurf", targets: ["SpaceSurf"]),
        .executable(name: "SpaceSurfBench", targets: ["SpaceSurfBench"]),
    ],
    targets: [
        .binaryTarget(
            name: "Sparkle",
            url: "https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-for-Swift-Package-Manager.zip",
            checksum: "4c2e48a3e50ebcc2c88a58a4c7264a1a99c3c31857ce754357afb9cdb323022a"
        ),
        .target(name: "DiskWalker"),
        .target(name: "ScanCore", dependencies: ["DiskWalker"]),
        .executableTarget(name: "SpaceSurf", dependencies: ["ScanCore", "Sparkle"],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        .executableTarget(name: "SpaceSurfBench", dependencies: ["ScanCore"]),
        .testTarget(name: "ScanCoreTests", dependencies: ["ScanCore"]),
        .testTarget(name: "SpaceSurfTests", dependencies: ["SpaceSurf", "ScanCore"]),
    ]
)
