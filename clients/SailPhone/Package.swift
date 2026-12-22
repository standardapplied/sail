// swift-tools-version: 6.2

import PackageDescription

let strict: [SwiftSetting] = [.enableUpcomingFeature("ExistentialAny")]

func kit(_ name: String) -> Target.Dependency {
    .product(name: name, package: "SailKit")
}

let package = Package(
    name: "SailPhone",
    platforms: [.iOS(.v26)],
    products: [
        .library(name: "SailTouchLook", targets: ["SailTouchLook"]),
        .library(name: "SailPhoneShell", targets: ["SailPhoneShell"]),
        .library(name: "SailPhoneSession", targets: ["SailPhoneSession"]),
        .library(name: "SailTouchChat", targets: ["SailTouchChat"]),
        .library(name: "SailPhoneChannels", targets: ["SailPhoneChannels"]),
        .library(name: "SailPhoneInbox", targets: ["SailPhoneInbox"]),
        .library(name: "SailPhoneTerminals", targets: ["SailPhoneTerminals"]),
        .library(name: "SailPhoneTerminalsDemo", targets: ["SailPhoneTerminalsDemo"]),
        .library(name: "SailTouchTerminal", targets: ["SailTouchTerminal"]),
        .library(name: "SailTouchTerminalDemo", targets: ["SailTouchTerminalDemo"]),
        .executable(name: "SailPhone", targets: ["SailPhone"]),
    ],
    dependencies: [.package(path: "../SailKit")],
    targets: [
        .target(name: "SailTouchLook", dependencies: [kit("SailDesign"), kit("SailVT")], swiftSettings: strict),
        .target(name: "SailPhoneShell", dependencies: ["SailTouchLook", kit("SailAPI"), kit("SailDesign")], swiftSettings: strict),
        .target(
            name: "SailPhoneSession",
            dependencies: ["SailPhoneShell", "SailTouchLook", kit("SailAPI"), kit("SailAccount"), kit("SailDesign"), kit("SailPanels"), kit("SailSession")],
            swiftSettings: strict
        ),
        .target(
            name: "SailTouchTerminal",
            dependencies: ["SailTouchLook", kit("SailDesign"), kit("SailRenderer"), kit("SailSurface"), kit("SailTerminal"), kit("SailVT")],
            swiftSettings: strict
        ),
        .target(
            name: "SailTouchTerminalDemo",
            dependencies: ["SailPhoneShell", "SailTouchTerminal", kit("SailAPI"), kit("SailSurface"), kit("SailTerminal"), kit("SailVT")],
            swiftSettings: strict
        ),
        .target(
            name: "SailPhoneTerminals",
            dependencies: [
                "SailPhoneShell", "SailPhoneSession", "SailTouchLook", "SailTouchTerminal", kit("SailAPI"), kit("SailChat"), kit("SailDesign"),
                kit("SailPanels"), kit("SailSession"), kit("SailSurface"), kit("SailTerminal"), kit("SailTerminalWire"), kit("SailVT"),
            ],
            swiftSettings: strict
        ),
        .target(
            name: "SailPhoneTerminalsDemo",
            dependencies: ["SailPhoneTerminals", "SailPhoneSession", "SailTouchTerminalDemo", kit("SailAPI"), kit("SailSurface"), kit("SailTerminal")],
            swiftSettings: strict
        ),
        .target(
            name: "SailTouchChat",
            dependencies: ["SailTouchLook", kit("SailAPI"), kit("SailChat"), kit("SailDesign"), kit("SailSession")],
            swiftSettings: strict
        ),
        .target(
            name: "SailPhoneChannels",
            dependencies: [
                "SailPhoneShell", "SailPhoneSession", "SailTouchLook", "SailTouchChat", kit("SailAPI"), kit("SailChat"), kit("SailDesign"),
                kit("SailPanels"), kit("SailSession"),
            ],
            swiftSettings: strict
        ),
        .target(
            name: "SailPhoneInbox",
            dependencies: ["SailPhoneShell", "SailPhoneSession", "SailTouchLook", kit("SailAPI"), kit("SailDesign"), kit("SailPanels"), kit("SailSession")],
            swiftSettings: strict
        ),
        .executableTarget(
            name: "SailPhone",
            dependencies: [
                "SailPhoneShell", "SailPhoneSession", "SailPhoneChannels", "SailPhoneInbox", "SailPhoneTerminals", "SailPhoneTerminalsDemo",
                "SailTouchTerminalDemo", "SailTouchChat", kit("SailAPI"),
            ],
            swiftSettings: strict
        ),
        .testTarget(name: "SailPhoneTests", dependencies: ["SailPhoneShell", "SailTouchLook", kit("SailAPI"), kit("SailDesign")], swiftSettings: strict),
        .testTarget(
            name: "SailPhoneSessionTests",
            dependencies: ["SailPhoneSession", "SailPhoneShell", "SailTouchLook", kit("SailAPI"), kit("SailAccount"), kit("SailKitTestSupport"), kit("SailSession")],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailTouchChatTests",
            dependencies: ["SailTouchChat", "SailTouchLook", kit("SailAPI"), kit("SailChat"), kit("SailDesign"), kit("SailSession")],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailPhoneChannelsTests",
            dependencies: [
                "SailPhoneChannels", "SailPhoneSession", "SailPhoneShell", "SailTouchLook", "SailTouchChat", kit("SailAPI"), kit("SailChat"), kit("SailDesign"),
                kit("SailPanels"), kit("SailSession"),
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailPhoneInboxTests",
            dependencies: ["SailPhoneInbox", "SailPhoneSession", "SailTouchLook", kit("SailAPI"), kit("SailDesign"), kit("SailPanels"), kit("SailSession")],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailPhoneTerminalsTests",
            dependencies: [
                "SailPhoneTerminals", "SailPhoneTerminalsDemo", "SailTouchTerminal", "SailPhoneSession", "SailPhoneShell", kit("SailAPI"), kit("SailKitTestSupport"), kit("SailPanels"),
                kit("SailSession"), kit("SailSurface"), kit("SailTerminal"),
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailTouchTerminalTests",
            dependencies: [
                "SailTouchTerminal", "SailTouchTerminalDemo", "SailTouchLook", kit("SailKitTestSupport"), kit("SailDesign"), kit("SailRenderer"), kit("SailSurface"),
                kit("SailTerminal"), kit("SailVT"),
            ],
            exclude: ["Goldens"],
            swiftSettings: strict
        ),
    ],
    swiftLanguageModes: [.v6]
)
