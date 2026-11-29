// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Crate",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Crate", targets: ["Crate"]),
    ],
    targets: [
        .executableTarget(
            name: "Crate",
            linkerSettings: [
                .linkedFramework("FoundationModels"),
                .linkedFramework("NaturalLanguage"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
