// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GlitchTip",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "GlitchTip", targets: ["GlitchTip"])
    ],
    targets: [
        .target(name: "GlitchTip"),
        .testTarget(
            name: "GlitchTipTests",
            dependencies: ["GlitchTip"],
            resources: [.copy("Fixtures")]
        ),
    ],
    swiftLanguageModes: [.v6]
)
