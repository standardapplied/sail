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
        .library(name: "SailPhoneAgents", targets: ["SailPhoneAgents"]),
        .library(name: "SailPhoneConfigure", targets: ["SailPhoneConfigure"]),
        .library(name: "SailPhoneConnectors", targets: ["SailPhoneConnectors"]),
        .library(name: "SailPhoneTerminals", targets: ["SailPhoneTerminals"]),
        .library(name: "SailTouchTerminal", targets: ["SailTouchTerminal"]),
        .library(name: "SailPhoneComposition", targets: ["SailPhoneComposition"]),
        .library(name: "SailPhoneComputer", targets: ["SailPhoneComputer"]),
        .library(name: "SailPhoneKnowledge", targets: ["SailPhoneKnowledge"]),
        .library(name: "SailTouchEditor", targets: ["SailTouchEditor"]),
        .executable(name: "SailPhone", targets: ["SailPhone"]),
        // The demo: the same app on the server's recorded wire, for the simulator's frames. A target named "…Demo…" is the
        // demo's, and ci/demo-free holds the SailPhone product apart from every one of them.
        .library(name: "SailPhoneShellDemo", targets: ["SailPhoneShellDemo"]),
        .library(name: "SailPhoneSessionDemo", targets: ["SailPhoneSessionDemo"]),
        .library(name: "SailTouchChatDemo", targets: ["SailTouchChatDemo"]),
        .library(name: "SailTouchTerminalDemo", targets: ["SailTouchTerminalDemo"]),
        .library(name: "SailPhoneTerminalsDemo", targets: ["SailPhoneTerminalsDemo"]),
        .library(name: "SailPhoneDemoLaunch", targets: ["SailPhoneDemoLaunch"]),
        .library(name: "SailPhoneComputerDemo", targets: ["SailPhoneComputerDemo"]),
        .executable(name: "SailPhoneDemo", targets: ["SailPhoneDemo"]),
    ],
    dependencies: [.package(path: "../SailKit")],
    targets: [
        .target(name: "SailTouchLook", dependencies: [kit("SailDesign"), kit("SailVT")], swiftSettings: strict),
        .target(name: "SailPhoneShell", dependencies: ["SailTouchLook", kit("SailAPI"), kit("SailDesign")], swiftSettings: strict),
        .target(name: "SailPhoneShellDemo", dependencies: ["SailPhoneShell", kit("SailAPI")], swiftSettings: strict),
        .target(
            name: "SailPhoneSession",
            dependencies: ["SailPhoneShell", "SailTouchLook", kit("SailAPI"), kit("SailAccount"), kit("SailDesign"), kit("SailSession")],
            swiftSettings: strict
        ),
        .target(
            name: "SailPhoneSessionDemo",
            dependencies: ["SailPhoneSession", "SailPhoneShell", "SailTouchLook", kit("SailAPI"), kit("SailAccount"), kit("SailSession")],
            swiftSettings: strict
        ),
        .target(
            name: "SailTouchTerminal",
            dependencies: ["SailTouchLook", kit("SailDesign"), kit("SailRenderer"), kit("SailSurface"), kit("SailTerminal"), kit("SailVT")],
            swiftSettings: strict
        ),
        .target(
            name: "SailTouchTerminalDemo",
            dependencies: ["SailPhoneShell", "SailPhoneShellDemo", "SailTouchTerminal", kit("SailAPI"), kit("SailSurface"), kit("SailTerminal"), kit("SailVT")],
            swiftSettings: strict
        ),
        .target(
            name: "SailPhoneTerminals",
            dependencies: [
                "SailPhoneShell", "SailPhoneSession", "SailTouchChat", "SailTouchLook", "SailTouchTerminal", kit("SailAPI"), kit("SailChat"),
                kit("SailDesign"), kit("SailPanels"), kit("SailSession"), kit("SailSurface"), kit("SailTerminal"), kit("SailTerminalWire"), kit("SailVT"),
            ],
            swiftSettings: strict
        ),
        .target(
            name: "SailPhoneTerminalsDemo",
            dependencies: ["SailPhoneTerminals", "SailPhoneSessionDemo", "SailTouchTerminalDemo", kit("SailAPI"), kit("SailSurface"), kit("SailTerminal")],
            swiftSettings: strict
        ),
        .target(
            name: "SailTouchChat",
            dependencies: ["SailTouchLook", kit("SailAPI"), kit("SailChat"), kit("SailDesign"), kit("SailPanels"), kit("SailSession")],
            swiftSettings: strict
        ),
        .target(
            name: "SailTouchChatDemo",
            dependencies: ["SailTouchChat", "SailTouchLook", kit("SailAPI"), kit("SailChat"), kit("SailDesign"), kit("SailSession")],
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
            dependencies: ["SailPhoneShell", "SailPhoneSession", "SailTouchLook", "SailTouchChat", kit("SailAPI"), kit("SailDesign"), kit("SailPanels"), kit("SailSession")],
            swiftSettings: strict
        ),
        .target(
            name: "SailPhoneAgents",
            dependencies: [
                "SailPhoneShell", "SailPhoneSession", "SailTouchLook", "SailTouchChat", kit("SailAPI"), kit("SailDesign"), kit("SailPanels"), kit("SailSession"),
                "SailTouchEditor",
            ],
            swiftSettings: strict
        ),
        .target(
            name: "SailPhoneConfigure",
            dependencies: [
                "SailPhoneShell", "SailPhoneSession", "SailPhoneAgents", "SailTouchLook", "SailTouchChat", kit("SailAPI"), kit("SailDesign"), kit("SailPanels"),
                kit("SailSession"),
                "SailTouchEditor", "SailPhoneComputer", kit("SailChat"),
            ],
            swiftSettings: strict
        ),
        .target(
            name: "SailPhoneConnectors",
            dependencies: [
                "SailPhoneShell", "SailPhoneSession", "SailPhoneConfigure", "SailTouchLook", "SailTouchChat", kit("SailAPI"), kit("SailDesign"), kit("SailPanels"),
                kit("SailSession"),
            ],
            swiftSettings: strict
        ),
        .target(
            name: "SailPhoneComputer",
            dependencies: [
                "SailPhoneShell", "SailPhoneSession", "SailPhoneChannels", "SailTouchChat", "SailTouchLook", kit("SailAPI"), kit("SailDesign"), kit("SailFiles"),
                kit("SailPanels"), kit("SailSession"), kit("SailTerminalWire"),
            ],
            swiftSettings: strict
        ),
        .target(
            name: "SailPhoneKnowledge",
            dependencies: [
                "SailPhoneShell", "SailPhoneSession", "SailPhoneChannels", "SailPhoneComputer", "SailTouchChat", "SailTouchLook", kit("SailAPI"), kit("SailChat"),
                kit("SailDesign"), kit("SailPanels"), kit("SailSession"),
                kit("SailVT"),
                "SailTouchEditor",
            ],
            swiftSettings: strict
        ),
        .target(
            name: "SailTouchEditor",
            dependencies: ["SailTouchChat", "SailTouchLook", kit("SailDesign"), kit("SailPanels"), kit("SailVT")],
            swiftSettings: strict
        ),
        .target(
            name: "SailPhoneComputerDemo",
            dependencies: ["SailPhoneComputer", "SailPhoneSessionDemo", kit("SailAPI"), kit("SailFiles"), kit("SailPanels"), kit("SailTerminalWire")],
            swiftSettings: strict
        ),
        .target(
            name: "SailPhoneComposition",
            dependencies: [
                "SailPhoneShell", "SailPhoneSession", "SailPhoneChannels", "SailPhoneInbox", "SailPhoneAgents", "SailPhoneTerminals", "SailTouchChat", kit("SailAPI"),
                kit("SailPanels"),
                "SailPhoneConfigure",
                "SailPhoneComputer",
                "SailPhoneKnowledge",
                "SailPhoneConnectors",
            ],
            swiftSettings: strict
        ),
        .executableTarget(name: "SailPhone", dependencies: ["SailPhoneComposition", "SailPhoneSession"], swiftSettings: strict),
        .target(
            name: "SailPhoneDemoLaunch",
            dependencies: [
                "SailPhoneComposition", "SailPhoneShell", "SailPhoneSession", "SailPhoneSessionDemo", "SailPhoneChannels", "SailPhoneInbox",
                "SailPhoneAgents", "SailPhoneTerminals", "SailPhoneTerminalsDemo", "SailTouchChat", kit("SailAPI"), kit("SailPanels"),
                "SailPhoneConfigure",
                "SailPhoneComputer", "SailPhoneComputerDemo",
                "SailPhoneKnowledge",
                "SailTouchEditor",
                "SailPhoneConnectors",
            ],
            swiftSettings: strict
        ),
        .executableTarget(
            name: "SailPhoneDemo",
            dependencies: ["SailPhoneComposition", "SailPhoneDemoLaunch", "SailPhoneShell", "SailTouchLook", "SailTouchTerminalDemo"],
            swiftSettings: strict
        ),
        .testTarget(name: "SailPhoneTests", dependencies: ["SailPhoneShell", "SailPhoneShellDemo", "SailTouchLook", kit("SailAPI"), kit("SailDesign")], swiftSettings: strict),
        .testTarget(
            name: "SailPhoneSessionTests",
            dependencies: [
                "SailPhoneSession", "SailPhoneSessionDemo", "SailPhoneShell", "SailPhoneShellDemo", "SailTouchLook", kit("SailAPI"), kit("SailAccount"),
                kit("SailKitTestSupport"), kit("SailSession"),
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailTouchChatTests",
            dependencies: ["SailTouchChat", "SailTouchLook", kit("SailAPI"), kit("SailChat"), kit("SailDesign"), kit("SailKitTestSupport"), kit("SailPanels"), kit("SailSession")],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailPhoneChannelsTests",
            dependencies: [
                "SailPhoneChannels", "SailPhoneSession", "SailPhoneSessionDemo", "SailPhoneShell", "SailTouchLook", "SailTouchChat", kit("SailAPI"), kit("SailChat"),
                kit("SailDesign"), kit("SailKitTestSupport"), kit("SailPanels"), kit("SailSession"),
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailPhoneAgentsTests",
            dependencies: [
                "SailPhoneAgents", "SailPhoneSession", "SailPhoneSessionDemo", "SailPhoneShell", kit("SailAPI"), kit("SailKitTestSupport"), kit("SailPanels"),
                kit("SailSession"),
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailPhoneConfigureTests",
            dependencies: [
                "SailPhoneConfigure", "SailPhoneSession", "SailPhoneSessionDemo", "SailPhoneShell", "SailPhoneAgents", kit("SailAPI"), kit("SailKitTestSupport"),
                kit("SailPanels"), kit("SailSession"),
                "SailTouchEditor", "SailTouchLook",
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailPhoneConnectorsTests",
            dependencies: [
                "SailPhoneConnectors", "SailPhoneConfigure", "SailPhoneSession", "SailPhoneSessionDemo", "SailPhoneShell", "SailTouchChat", kit("SailAPI"),
                kit("SailKitTestSupport"), kit("SailPanels"), kit("SailSession"),
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailPhoneInboxTests",
            dependencies: [
                "SailPhoneInbox", "SailPhoneSession", "SailPhoneSessionDemo", "SailTouchLook", kit("SailAPI"), kit("SailDesign"), kit("SailPanels"), kit("SailSession"),
                "SailTouchChat", kit("SailChat"),
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailPhoneTerminalsTests",
            dependencies: [
                "SailPhoneTerminals", "SailPhoneTerminalsDemo", "SailTouchTerminal", "SailPhoneSession", "SailPhoneSessionDemo", "SailPhoneShell", kit("SailAPI"), kit("SailKitTestSupport"), kit("SailPanels"),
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
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailPhoneComputerTests",
            dependencies: [
                "SailPhoneComputer", "SailPhoneComputerDemo", "SailPhoneSession", "SailPhoneSessionDemo", "SailPhoneShell", "SailPhoneShellDemo", kit("SailAPI"), kit("SailFiles"), kit("SailPanels"),
                kit("SailSession"), kit("SailTerminalWire"),
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailPhoneKnowledgeTests",
            dependencies: [
                "SailPhoneKnowledge", "SailPhoneSession", "SailPhoneSessionDemo", "SailPhoneShell", "SailTouchLook", kit("SailAPI"), kit("SailKitTestSupport"),
                kit("SailPanels"), kit("SailSession"),
                kit("SailDesign"),
                "SailPhoneShellDemo",
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailTouchEditorTests",
            dependencies: ["SailTouchEditor", "SailTouchLook", kit("SailAPI"), kit("SailDesign"), kit("SailPanels")],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailPhoneDemoTests",
            dependencies: [
                "SailPhoneDemoLaunch", "SailPhoneComposition", "SailPhoneSession", "SailPhoneSessionDemo", "SailPhoneShell", "SailPhoneInbox", "SailPhoneTerminals",
                "SailPhoneChannels",
                kit("SailPanels"),
                "SailPhoneConfigure",
                "SailPhoneTerminalsDemo",
                "SailPhoneKnowledge", kit("SailAPI"), "SailPhoneSessionDemo",
                "SailPhoneConnectors",
                "SailPhoneAgents",
            ],
            swiftSettings: strict
        ),
    ],
    swiftLanguageModes: [.v6]
)
