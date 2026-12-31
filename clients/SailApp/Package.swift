// swift-tools-version: 6.2

import PackageDescription

let strict: [SwiftSetting] = [.enableUpcomingFeature("ExistentialAny")]

func kit(_ name: String) -> Target.Dependency {
    .product(name: name, package: "SailKit")
}

let package = Package(
    name: "SailApp",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "SailTerminalView", targets: ["SailTerminalView"]),
        .executable(name: "Sail", targets: ["Sail"]),
        .executable(name: "SailDrive", targets: ["SailDrive"]),
        .executable(name: "SailGallery", targets: ["SailGallery"]),
        .executable(name: "SailShots", targets: ["SailShots"]),
    ],
    dependencies: [.package(path: "../SailKit")],
    targets: [
        .target(name: "SailLook", dependencies: [kit("SailDesign"), kit("SailSurface"), kit("SailVT")], swiftSettings: strict),
        .target(name: "SailControls", dependencies: ["SailLook", kit("SailAPI"), kit("SailChat")], swiftSettings: strict),
        .target(
            name: "SailTerminalView",
            dependencies: [kit("SailRenderer"), "SailLook", kit("SailSurface"), kit("SailTerminal"), kit("SailVT")],
            swiftSettings: strict
        ),
        .target(
            name: "SailShell",
            dependencies: [
                kit("SailAccount"), "SailControls", "SailLook", "SailTerminalView", kit("SailAPI"), kit("SailChat"), kit("SailFiles"), kit("SailPanels"), kit("SailRenderer"), kit("SailSession"), kit("SailSurface"),
                kit("SailTerminal"), kit("SailTerminalWire"), kit("SailVT"),
            ],
            swiftSettings: strict
        ),
        .executableTarget(name: "Sail", dependencies: ["SailShell"], swiftSettings: strict),
        .target(name: "SailTestPasskey", dependencies: [kit("SailAPI")], swiftSettings: strict),
        .executableTarget(
            name: "SailDrive",
            dependencies: [
                "SailShell", kit("SailAccount"), "SailControls", "SailKitSheet", "SailLook", "SailTestPasskey", "SailTerminalView", kit("SailRenderer"), kit("SailAPI"), kit("SailMeasures"), kit("SailSurface"),
                kit("SailTerminal"), kit("SailVT"), kit("SailKitTestSupport"), kit("SailFiles"), kit("SailPanels"), kit("SailTerminalWire"), kit("SailSession"),
            ],
            swiftSettings: strict
        ),
        .target(name: "SailKitSheet", dependencies: ["SailControls", "SailLook", kit("SailAPI"), kit("SailVT")], swiftSettings: strict),
        .executableTarget(name: "SailShots", dependencies: ["SailShell", "SailControls", "SailKitSheet", "SailLook", kit("SailAPI"), kit("SailSession")], swiftSettings: strict),
        .executableTarget(name: "SailGallery", dependencies: ["SailControls", "SailLook", "SailShell", kit("SailAPI"), kit("SailChat"), kit("SailSession")], swiftSettings: strict),
        .testTarget(
            name: "SailRendererTests",
            dependencies: [kit("SailRenderer"), "SailLook", kit("SailSurface"), kit("SailVT"), kit("SailKitTestSupport")],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailTerminalViewTests",
            dependencies: ["SailTerminalView", "SailShell", kit("SailRenderer"), "SailLook", kit("SailSurface"), kit("SailTerminal"), kit("SailTerminalWire"), kit("SailVT"), kit("SailKitTestSupport")],
            swiftSettings: strict
        ),
        .testTarget(name: "SailGalleryTests", dependencies: ["SailGallery", "SailControls", "SailLook", kit("SailKitTestSupport")], swiftSettings: strict),
        .testTarget(name: "SailControlsTests", dependencies: ["SailControls", "SailLook", kit("SailAPI"), kit("SailKitTestSupport"), kit("SailRenderer")], swiftSettings: strict),
        .testTarget(
            name: "SailShellTests",
            dependencies: [
                "SailShell", kit("SailAccount"), "SailControls", "SailLook", "SailTerminalView", "SailTestPasskey", kit("SailAPI"), kit("SailChat"), kit("SailRenderer"), kit("SailVT"),
                kit("SailTerminal"), kit("SailTerminalWire"), kit("SailKitTestSupport"), kit("SailFiles"), kit("SailPanels"), kit("SailSession"),
            ],
            swiftSettings: strict
        ),
    ],
    swiftLanguageModes: [.v6]
)
