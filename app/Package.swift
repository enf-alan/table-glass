// swift-tools-version: 6.2
import PackageDescription

// The app is built by scripts/build.sh, which first builds the Rust core,
// generates the two "generated" targets below, and passes the linker the
// folder that holds libtableglass_core.a.
let package = Package(
    name: "TableGlass",
    platforms: [.macOS("26.0")],
    targets: [
        // Generated: the C header of the Rust core.
        .systemLibrary(name: "tableglass_coreFFI", path: "Sources/tableglass_coreFFI"),
        // Generated: the Swift API of the Rust core.
        .target(
            name: "TableGlassCore",
            dependencies: ["tableglass_coreFFI"],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedLibrary("tableglass_core"),
                // For encrypted SQLite files, and for looking up mongodb+srv addresses.
                .linkedFramework("Security"), .linkedFramework("SystemConfiguration"),
            ]
        ),
        // Window-server calls that AppKit does not expose (background blur radius).
        .target(name: "CGSPrivate"),
        // All of the app's code, as a library so tests can import it.
        .target(name: "TableGlassKit", dependencies: ["TableGlassCore", "CGSPrivate"]),
        .executableTarget(name: "TableGlass", dependencies: ["TableGlassKit"]),
        // Bundled with the app: MCP over standard input and output.
        .executableTarget(name: "tableglass-mcp"),
        .testTarget(name: "TableGlassKitTests", dependencies: ["TableGlassKit"]),
    ]
)
