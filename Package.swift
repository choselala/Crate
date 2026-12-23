// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Crate",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Crate", targets: ["Crate"]),
    ],
    targets: [
        // Shared with the owner's other apps. A copy, because CI can't fetch the private package:
        // see tools/sync-adoniskit.sh. Never edit it here.
        .target(name: "AdonisKit", path: "Vendor/AdonisKit", exclude: ["SOURCE.txt"]),
        .executableTarget(
            name: "Crate",
            dependencies: ["AdonisKit"],
            linkerSettings: [
                .linkedFramework("FoundationModels"),
                .linkedFramework("NaturalLanguage"),
            ]
        ),
    ],
    swiftLanguageModes: [.v5]
)
