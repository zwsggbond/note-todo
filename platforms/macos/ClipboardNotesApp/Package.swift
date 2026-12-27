// swift-tools-version: 6.0
import PackageDescription
import Foundation

// Swift Build may invoke the compiler from the parent of the package directory.
// Resolve external dependencies relative to this manifest, not the process cwd.
let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let sparklePath = packageRoot.appendingPathComponent("../../vendor/sparkle").standardized.path
let corePath = packageRoot.appendingPathComponent("../../../core/target/release").standardized.path

let package = Package(
    name: "ClipboardNotes",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "ClipboardNotes",
            path: "Sources/ClipboardNotes",
            publicHeadersPath: "include",
            cSettings: [
                .headerSearchPath("include")
            ],
            swiftSettings: [.unsafeFlags(["-F", sparklePath])],
            linkerSettings: [
                .linkedFramework("Sparkle"),
                .unsafeFlags(["-F", sparklePath, "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
                .linkedLibrary("clipboard_notes_core"),
                .unsafeFlags(["-L", corePath])
            ]
        )
    ]
)
