// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VidKap",
    platforms: [.macOS(.v14)],
    targets: [
        // Socket and message framing shared by the app and the small helper Chrome starts.
        .target(name: "VidKapBridge"),
        // Everything except the windows: finding videos, downloading, converting, the queue.
        .target(name: "VidKapCore", dependencies: ["VidKapBridge"]),
        .executableTarget(name: "VidKap", dependencies: ["VidKapCore", "VidKapBridge"]),
        .executableTarget(name: "vidkap-host", dependencies: ["VidKapBridge"], path: "Sources/VidKapHost"),
        .testTarget(
            name: "VidKapCoreTests",
            dependencies: ["VidKapCore", "VidKapBridge"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
