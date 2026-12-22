// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Reform",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ReformCore", targets: ["ReformCore"]),
        .executable(name: "Reform", targets: ["ReformApp"])
    ],
    targets: [
        .target(
            name: "ReformCore",
            resources: [
                .copy("Resources/lottie.min.js"),
                .copy("Resources/reform_icon.png"),
                .copy("Resources/Reform.svg"),
                .copy("Resources/Reform-App.svg"),
                .copy("Resources/Reform.icns")
            ]
        ),
        .executableTarget(
            name: "ReformApp",
            dependencies: ["ReformCore"]
        ),
        .testTarget(
            name: "ReformCoreTests",
            dependencies: ["ReformCore"]
        )
    ]
)
