// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Wispad",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "WispadCore", targets: ["WispadCore"]),
        .library(name: "LocalVoice", targets: ["LocalVoice"])
    ],
    targets: [
        .target(
            name: "WispadCore",
            path: "Sources/WispadCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // Moteur de transcription local (MIT), seule dépendance externe : version et empreinte figées.
        .binaryTarget(
            name: "CTranscribe",
            url: "https://github.com/handy-computer/transcribe.cpp/releases/download/v0.6.0/TranscribeCpp.xcframework.zip",
            checksum: "f28118bb9223a5165319fff039af5ba0c8d645b55840ea9644c7d9ca88363ccd"
        ),
        .target(
            name: "LocalVoice",
            dependencies: ["CTranscribe", "WispadCore"],
            path: "Sources/LocalVoice"
        ),
        .target(
            name: "WispadApp",
            dependencies: ["WispadCore", "LocalVoice"],
            path: "Sources/Wispad",
            exclude: ["App/AppMain.swift", "Info.plist", "Wispad.entitlements", "Assets.xcassets", "AppIcon.icon", "Localizable.xcstrings", "InfoPlist.xcstrings"]
        ),
        .testTarget(
            name: "WispadAppTests",
            dependencies: ["WispadApp"],
            path: "Tests/WispadAppTests"
        ),
        .testTarget(
            name: "LocalVoiceTests",
            dependencies: ["LocalVoice"],
            path: "Tests/LocalVoiceTests"
        ),
        .testTarget(
            name: "WispadCoreTests",
            dependencies: ["WispadCore"],
            path: "Tests/WispadCoreTests"
        )
    ]
)
