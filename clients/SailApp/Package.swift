// swift-tools-version: 6.2

import PackageDescription

let strict: [SwiftSetting] = [.enableUpcomingFeature("ExistentialAny")]

func kit(_ name: String) -> Target.Dependency {
    .product(name: name, package: "SailKit")
}

let package = Package(
    name: "SailApp",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "SailTerminalView", targets: ["SailTerminalView"]),
        .executable(name: "Sail", targets: ["Sail"]),
        .executable(name: "SailDrive", targets: ["SailDrive"]),
    ],
    dependencies: [.package(path: "../SailKit")],
    targets: [
        .target(name: "SailLook", dependencies: [kit("SailDesign"), kit("SailSurface"), kit("SailVT")], swiftSettings: strict),
        .target(name: "SailControls", dependencies: ["SailLook", kit("SailAPI")], swiftSettings: strict),
        .target(name: "SailRenderer", dependencies: ["SailLook", kit("SailSurface"), kit("SailVT")], swiftSettings: strict),
        .target(
            name: "SailTerminalView",
            dependencies: ["SailRenderer", "SailLook", kit("SailSurface"), kit("SailTerminal"), kit("SailVT")],
            swiftSettings: strict
        ),
        .target(name: "SailAccount", dependencies: [kit("SailAPI")], swiftSettings: strict),
        .target(
            name: "SailShell",
            dependencies: [
                "SailAccount", "SailControls", "SailLook", "SailTerminalView", kit("SailAPI"), kit("SailChat"), kit("SailFiles"), kit("SailSurface"), kit("SailTerminal"),
                kit("SailTerminalWire"), kit("SailVT"), kit("SailWorkbench"),
            ],
            swiftSettings: strict
        ),
        .executableTarget(name: "Sail", dependencies: ["SailShell"], swiftSettings: strict),
        .target(name: "SailTestPasskey", dependencies: [kit("SailAPI")], swiftSettings: strict),
        .executableTarget(
            name: "SailDrive",
            dependencies: [
                "SailShell", "SailAccount", "SailControls", "SailLook", "SailTestPasskey", "SailTerminalView", "SailRenderer", kit("SailAPI"), kit("SailMeasures"), kit("SailSurface"),
                kit("SailTerminal"), kit("SailVT"), kit("SailWorkbench"), kit("SailKitTestSupport"), kit("SailFiles"), kit("SailTerminalWire"),
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailRendererTests",
            dependencies: ["SailRenderer", "SailLook", kit("SailSurface"), kit("SailVT"), kit("SailKitTestSupport")],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailTerminalViewTests",
            dependencies: ["SailTerminalView", "SailShell", "SailRenderer", "SailLook", kit("SailSurface"), kit("SailTerminal"), kit("SailTerminalWire"), kit("SailVT"), kit("SailKitTestSupport")],
            swiftSettings: strict
        ),
        .testTarget(name: "SailControlsTests", dependencies: ["SailControls", "SailLook", kit("SailKitTestSupport")], swiftSettings: strict),
        .testTarget(
            name: "SailShellTests",
            dependencies: [
                "SailShell", "SailAccount", "SailControls", "SailLook", "SailTerminalView", "SailTestPasskey", kit("SailAPI"), kit("SailChat"), kit("SailVT"), kit("SailWorkbench"),
                kit("SailTerminal"), kit("SailTerminalWire"), kit("SailKitTestSupport"), kit("SailFiles"),
            ],
            swiftSettings: strict
        ),
    ],
    swiftLanguageModes: [.v6]
)
