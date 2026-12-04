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
        .executable(name: "SailPhone", targets: ["SailPhone"]),
        .executable(name: "SailPhoneDrive", targets: ["SailPhoneDrive"]),
    ],
    dependencies: [.package(path: "../SailKit")],
    targets: [
        .target(
            name: "SailTouch", dependencies: [kit("SailChat"), kit("SailDesign"), kit("SailRenderer"), kit("SailSurface"), kit("SailTerminal"), kit("SailVT")],
            swiftSettings: strict
        ),
        .target(
            name: "SailPhoneShell",
            dependencies: [
                "SailTouch", kit("SailAccount"), kit("SailAPI"), kit("SailChat"), kit("SailDesign"), kit("SailRenderer"), kit("SailSurface"), kit("SailTerminal"), kit("SailTerminalWire"),
                kit("SailVT"), kit("SailWorkbench"),
            ],
            swiftSettings: strict
        ),
        .executableTarget(name: "SailPhone", dependencies: ["SailPhoneShell"], swiftSettings: strict),
        .executableTarget(
            name: "SailPhoneDrive",
            dependencies: [
                "SailPhoneShell", "SailTouch", kit("SailAPI"), kit("SailChat"), kit("SailDesign"), kit("SailKitTestSupport"), kit("SailRenderer"), kit("SailSurface"),
                kit("SailTerminal"), kit("SailTerminalWire"), kit("SailVT"), kit("SailWorkbench"),
            ],
            swiftSettings: strict
        ),
        .testTarget(
            name: "SailTouchTests",
            dependencies: [
                "SailPhoneShell", "SailTouch", kit("SailAPI"), kit("SailChat"), kit("SailDesign"), kit("SailKitTestSupport"), kit("SailRenderer"), kit("SailSurface"), kit("SailTerminal"),
                kit("SailTerminalWire"), kit("SailWorkbench"),
            ],
            swiftSettings: strict
        ),
    ],
    swiftLanguageModes: [.v6]
)
