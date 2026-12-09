// swift-tools-version: 6.2

import Foundation
import PackageDescription

/// `#if LOCAL_HOST`: what only a machine that hosts its own shells has, its terminal host, the
/// processes it starts, and its folders and disk. A Mac's, and Linux's, which builds it for the
/// kit's tests; never an iOS build's, whose app starts no process and lists no folder of the
/// person's. The platforms are named, so one added later is left out until it is.
let localHost: SwiftSetting = .define("LOCAL_HOST", .when(platforms: [.macOS, .linux]))

let strict: [SwiftSetting] = [.enableUpcomingFeature("ExistentialAny"), localHost]

let apple: [Platform] = [.macOS, .iOS]

/// `#if HAS_SQLITE`: the store of the local copy needs SQLite's own library. An Apple platform has
/// it; Linux has it where `libsqlite3-dev` is installed, which the manifest reads from its header,
/// so a machine without it still builds the kit, with the store's platform-free core alone.
let sqliteOnLinux = FileManager.default.fileExists(atPath: "/usr/include/sqlite3.h")

#if os(Linux)
if !sqliteOnLinux, ProcessInfo.processInfo.environment["CI"] != nil {
    fatalError("SailKit on Linux needs libsqlite3-dev for the local copy: sudo apt-get install -y libsqlite3-dev")
}
#endif

let localCopy: [SwiftSetting] = strict + [
    .define("HAS_SQLITE", .when(platforms: sqliteOnLinux ? [.macOS, .iOS, .linux] : [.macOS, .iOS]))
]

let package = Package(
    name: "SailKit",
    platforms: [.macOS(.v15), .iOS(.v26)],
    products: [
        .library(name: "SailAPI", targets: ["SailAPI"]),
        .library(name: "SailEvents", targets: ["SailEvents"]),
        .library(name: "SailTerminalWire", targets: ["SailTerminalWire"]),
        .library(name: "SailVT", targets: ["SailVT"]),
        .library(name: "SailTerminal", targets: ["SailTerminal"]),
        .library(name: "SailFiles", targets: ["SailFiles"]),
        .library(name: "SailSurface", targets: ["SailSurface"]),
        .library(name: "SailRenderer", targets: ["SailRenderer"]),
        .library(name: "SailWorkbench", targets: ["SailWorkbench"]),
        .library(name: "SailMeasures", targets: ["SailMeasures"]),
        .library(name: "SailDesign", targets: ["SailDesign"]),
        .library(name: "SailChat", targets: ["SailChat"]),
        .library(name: "SailAccount", targets: ["SailAccount"]),
        .library(name: "SailLocalCopy", targets: ["SailLocalCopy"]),
        .library(name: "SailSync", targets: ["SailSync"]),
        .library(name: "SailKitTestSupport", targets: ["SailKitTestSupport"]),
        .executable(name: "sail-term-probe", targets: ["sail-term-probe"]),
    ],
    targets: [
        .binaryTarget(
            name: "GhosttyVt",
            url: "https://release.files.ghostty.org/libghostty-vt/1.0.1/ghostty-vt-1.0.1.xcframework.zip",
            checksum: "c0f9631277f726154c8f521954d17cdc41aac4626fc0df8cf925a19ee58e829b"
        ),
        .systemLibrary(name: "CGhosttyVT", pkgConfig: "libghostty-vt"),
        .target(name: "SailAPI", swiftSettings: strict),
        .target(name: "SailEvents", dependencies: ["SailAPI"], swiftSettings: strict),
        .target(name: "SailTerminalWire", dependencies: ["SailAPI"], swiftSettings: strict),
        .target(
            name: "SailVT",
            dependencies: [
                .target(name: "GhosttyVt", condition: .when(platforms: apple)),
                .target(name: "CGhosttyVT", condition: .when(platforms: [.linux])),
            ],
            swiftSettings: strict
        ),
        .target(
            name: "SailTerminal",
            dependencies: ["SailAPI", "SailTerminalWire", "SailVT"],
            swiftSettings: strict
        ),
        .target(name: "SailFiles", dependencies: ["SailAPI", "SailTerminal", "SailTerminalWire"], swiftSettings: strict),
        .target(name: "SailSurface", dependencies: ["SailVT", "SailTerminal"], swiftSettings: strict),
        .target(name: "SailRenderer", dependencies: ["SailDesign", "SailSurface", "SailVT"], swiftSettings: strict),
        .target(name: "SailWorkbench", dependencies: ["SailAPI", "SailTerminalWire"], swiftSettings: strict),
        .target(name: "SailMeasures", dependencies: ["SailSurface", "SailTerminal"], swiftSettings: strict),
        .target(name: "SailDesign", dependencies: ["SailAPI", "SailVT"], swiftSettings: strict),
        .target(name: "SailChat", dependencies: ["SailAPI", "SailDesign", "SailFiles", "SailWorkbench"], swiftSettings: strict),
        .target(name: "SailAccount", dependencies: ["SailAPI"], swiftSettings: strict),
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3", providers: [.apt(["libsqlite3-dev"])]),
        .target(
            name: "SailLocalCopy",
            dependencies: ["SailAPI"] + (sqliteOnLinux ? [.target(name: "CSQLite", condition: .when(platforms: [.linux]))] : []),
            swiftSettings: localCopy
        ),
        .target(name: "SailSync", dependencies: ["SailAPI", "SailEvents", "SailLocalCopy"], swiftSettings: localCopy),
        .executableTarget(
            name: "sail-term-probe",
            dependencies: ["SailAPI", "SailMeasures", "SailSurface", "SailTerminal", "SailVT", "SailWorkbench"],
            swiftSettings: strict
        ),
        .target(
            name: "SailKitTestSupport",
            dependencies: ["SailAPI", "SailRenderer", "SailSurface", "SailTerminal", "SailTerminalWire", "SailVT"],
            path: "Tests/SailKitTestSupport",
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailAPITests",
            dependencies: ["SailAPI", "SailKitTestSupport"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailLocalCopyTests",
            dependencies: ["SailLocalCopy", "SailAPI", "SailKitTestSupport"],
            swiftSettings: localCopy
        ),
        .testTarget(
            name: "SailSyncTests",
            dependencies: ["SailSync", "SailLocalCopy", "SailEvents", "SailAPI", "SailKitTestSupport"],
            swiftSettings: localCopy
        ),
        .testTarget(
            name: "SailEventsTests",
            dependencies: ["SailEvents", "SailKitTestSupport"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailTerminalWireTests",
            dependencies: ["SailTerminalWire", "SailKitTestSupport"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailVTTests",
            dependencies: [
                "SailVT", "SailKitTestSupport",
                .target(name: "GhosttyVt", condition: .when(platforms: apple)),
                .target(name: "CGhosttyVT", condition: .when(platforms: [.linux])),
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailTerminalTests",
            dependencies: ["SailFiles", "SailMeasures", "SailSurface", "SailTerminal", "SailTerminalWire", "SailVT", "SailWorkbench", "sail-term-probe", "SailKitTestSupport"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailFilesTests",
            dependencies: ["SailFiles", "SailAPI", "SailTerminal", "SailTerminalWire", "SailKitTestSupport"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailWorkbenchTests",
            dependencies: ["SailWorkbench", "SailAPI", "SailTerminalWire", "SailKitTestSupport"],
            swiftSettings: strict
        ),
        .testTarget(name: "SailMeasuresTests", dependencies: ["SailKitTestSupport", "SailMeasures", "SailSurface"], swiftSettings: strict),
        .testTarget(name: "SailDesignTests", dependencies: ["SailDesign", "SailAPI", "SailVT"], swiftSettings: strict),
        .testTarget(
            name: "SailChatTests",
            dependencies: ["SailChat", "SailAPI", "SailDesign", "SailFiles", "SailTerminal", "SailTerminalWire", "SailWorkbench", "SailKitTestSupport"],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailSurfaceTests",
            dependencies: ["SailSurface", "SailVT", "SailKitTestSupport"],
            swiftSettings: strict
        ),
    ],
    swiftLanguageModes: [.v6]
)
