// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SiliconVideoEngine",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "sve", targets: ["SiliconVideoEngine"])
    ],
    targets: [
        .target(
            name: "SVECoreCPP",
            path: "Sources/SVECoreCPP",
            publicHeadersPath: "include",
            cxxSettings: [
                .unsafeFlags(["-std=c++20", "-O3", "-mcpu=apple-m4"], .when(configuration: .release)),
                .unsafeFlags(["-std=c++20", "-O2"], .when(configuration: .debug))
            ]
        ),
        .executableTarget(
            name: "SiliconVideoEngine",
            dependencies: ["SVECoreCPP"],
            swiftSettings: [
                .unsafeFlags(["-O", "-whole-module-optimization"], .when(configuration: .release))
            ],
            linkerSettings: [
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("MetalFX"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVFAudio"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("Vision"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Speech"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Network"),
                .linkedFramework("FoundationModels"),
                .linkedFramework("Photos")
            ]
        )
    ],
    cxxLanguageStandard: .cxx20
)
