// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Convx",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .executable(name: "Convx", targets: ["Convx"])
    ],
    targets: [
        .executableTarget(
            name: "Convx",
            path: "Sources/Convx",
            resources: [
                .copy("Resources/Fonts"),
                .copy("Resources/AppIcon.png")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("MediaPlayer"),
                .linkedFramework("WebKit"),
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreText"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CryptoKit")
            ]
        )
    ]
)
