// swift-tools-version: 5.9
import PackageDescription
import AppleProductTypes

let package = Package(
    name: "Novi Apple Intelligence",
    platforms: [.iOS("26.0")],
    products: [
        .iOSApplication(
            name: "Novi",
            targets: ["AppModule"],
            bundleIdentifier: "com.novi.playgroundsafe",
            displayVersion: "7.10.100",
            bundleVersion: "342",
            appIcon: .placeholder(icon: .pencil),
            accentColor: .presetColor(.blue),
            supportedDeviceFamilies: [.pad],
            supportedInterfaceOrientations: [
                .portrait,
                .landscapeRight,
                .landscapeLeft,
                .portraitUpsideDown(.when(deviceFamilies: [.pad]))
            ],
            capabilities: [
                .microphone(purposeString: "Novi records lectures only after you tap Record."),
                .speechRecognition(purposeString: "Novi turns your recorded lectures into text so it can help you learn.")
            ],
            additionalInfoPlistContentFilePath: "NoviAdditionalInfo.plist"
        )
    ],
    targets: [
        .executableTarget(
            name: "AppModule",
            path: "Sources",
            resources: [.process("Resources")]
        )
    ]
)
