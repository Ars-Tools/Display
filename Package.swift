// swift-tools-version: 6.3

import PackageDescription
#if canImport(AppleProductTypes)
import AppleProductTypes

let package = Package(
    name: "Display",
    platforms: [
        .iOS("26.0"),
        .macCatalyst("26.0")
    ],
    products: [
        .iOSApplication(
            name: "Display",
            targets: ["App"],
            bundleIdentifier: "tools.ars.display",
            displayVersion: "1.0",
            bundleVersion: "1",
            appIcon: .asset("AppIcon"),
            supportedDeviceFamilies: [
                .pad
            ],
            supportedInterfaceOrientations: [
                .portrait,
                .landscapeRight,
                .landscapeLeft,
                .portraitUpsideDown
            ],
            capabilities: [
                .camera(purposeString: "Connects to an external UVC HDMI capture device to display its video signal on screen."),
                .microphone(purposeString: "Captures the HDMI audio stream from the connected UVC capture device for speaker playback.")
            ],
            appCategory: .productivity,
            additionalInfoPlistContentFilePath: "Info.plist"
        )
    ],
    dependencies: [
        .package(path: "../App.swiftpm")
    ],
    targets: [
        .executableTarget(
            name: "App",
            path: "Sources"
        )
    ],
    swiftLanguageModes: [.version("6")]
)
#else
let package = Package(
    name: "Display",
    platforms: [
        .iOS("26.0"),
        .macCatalyst("26.0"),
        .macOS("26.0")
    ],
    dependencies: [
        .package(path: "../App.swiftpm")
    ],
    targets: [
        .executableTarget(
            name: "App",
            path: "Sources",
            exclude: ["Assets.xcassets"]
        ),
        .testTarget(
            name: "AppTests",
            dependencies: ["App"],
            path: "Tests"
        )
    ],
    swiftLanguageModes: [.version("6")]
)
#endif
