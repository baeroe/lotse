// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Lotse",
    // Quellsprache der Texte für den Nutzer: Schlüssel im String Catalog sind die deutschen Texte im Code (V2 Aufgabe 9).
    defaultLocalization: "de",
    platforms: [.macOS("27.0")],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "1.0.0-rc.2"),
    ],
    targets: [
        // Der String Catalog liegt in Core: dort entstehen die meisten Texte für den Nutzer (Rückfragen, Insel, Bestätigungen,
        // Fehler); LotseMac und die App lesen ihn über `L(…)` mit.
        .target(name: "LotseCore", resources: [.process("Resources")]),
        .target(
            name: "LotseMCP",
            dependencies: [
                "LotseCore",
                .product(name: "MCP", package: "swift-sdk"),
            ]
        ),
        .target(
            name: "LotseMac",
            dependencies: ["LotseCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .executableTarget(
            name: "Lotse",
            dependencies: ["LotseCore", "LotseMac", "LotseMCP"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .executableTarget(name: "ClickTarget"),
        .executableTarget(name: "EchoMCPServer", dependencies: [.product(name: "MCP", package: "swift-sdk")]),
        // Modell-Prüfstand (`make eval`, `make bench`): ohne AppKit, Rechte und MCP-Server.
        .executableTarget(name: "LotseBench", dependencies: ["LotseCore"]),
        .testTarget(name: "LotseCoreTests", dependencies: ["LotseCore"]),
        .testTarget(name: "LotseBenchTests", dependencies: ["LotseBench", "LotseCore"]),
        .testTarget(
            name: "LotseMCPTests",
            dependencies: ["LotseMCP", "LotseCore", .product(name: "MCP", package: "swift-sdk")]
        ),
        .testTarget(
            name: "LotseMacTests",
            dependencies: ["LotseMac", "LotseCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
