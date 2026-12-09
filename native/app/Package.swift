// swift-tools-version: 5.9
// neoDEX, native: AppKit windows, Ghostty's engine (libghostty) for each pane, shells kept
// by neodexd. Build GhosttyKit first: see native/README.md.
import PackageDescription

let package = Package(
    name: "NeoDEX",
    platforms: [.macOS(.v13)],
    targets: [
        // A link to native/vendor/ghostty/macos/GhosttyKit.xcframework (built from Ghostty's source).
        .binaryTarget(name: "GhosttyKit", path: "GhosttyKit.xcframework"),
        // neoDEX's shared Rust core (native/corelib), built by build.sh before this.
        .systemLibrary(name: "CNeodexCore", path: "Sources/CNeodexCore"),
        .executableTarget(
            name: "NeoDEX",
            dependencies: ["GhosttyKit", "CNeodexCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreText"),
                .linkedFramework("IOSurface"),
                .linkedFramework("IOKit"),
                .linkedFramework("DiskArbitration"),
                .linkedFramework("OpenDirectory"),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedLibrary("c++"),
                .unsafeFlags(["-L", "../corelib/target/release"]),
            ]
        ),
    ]
)
