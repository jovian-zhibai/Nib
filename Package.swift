// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Nib",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "Packages/Bonsplit"),
    ],
    targets: [
        .target(
            name: "NibCore",
            dependencies: [
                .product(name: "Bonsplit", package: "Bonsplit"),
            ],
            path: "Sources",
            exclude: ["Info.plist", "nib.entitlements", "nib-direct.entitlements"],
            resources: [.process("Resources")],
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker", "Sources/Info.plist"])
            ]
        ),
        .executableTarget(
            name: "Nib",
            dependencies: ["NibCore"],
            path: "Executable"
        ),
        .testTarget(
            name: "NibTests",
            dependencies: ["NibCore"],
            path: "Tests"
        ),
    ]
)