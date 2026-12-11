// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BuildEvidence",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "BuildEvidence", targets: ["BuildEvidence"]),
        // Real captured logs for the demo app and the tests. Apps using the library don't need it.
        .library(name: "BuildEvidenceSamples", targets: ["BuildEvidenceSamples"]),
        // A macOS command-line tool for trying the packer on your own logs. Not an app.
        .executable(name: "build-evidence", targets: ["build-evidence"])
    ],
    targets: [
        .target(name: "BuildEvidence"),
        .target(
            name: "BuildEvidenceSamples",
            resources: [.copy("Samples")]
        ),
        .executableTarget(
            name: "build-evidence",
            dependencies: ["BuildEvidence"]
        ),
        .testTarget(
            name: "BuildEvidenceTests",
            dependencies: ["BuildEvidence", "BuildEvidenceSamples"],
            resources: [.copy("Fixtures")]
        )
    ]
)
