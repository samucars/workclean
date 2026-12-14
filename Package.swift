// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WorkClean",
    platforms: [.macOS(.v13)],
    targets: [
        // Scanning, accounting and cleaning. No AppKit, shared by both front ends.
        .target(name: "WorkCleanCore"),
        // On-demand command line tool.
        .executableTarget(name: "workclean", dependencies: ["WorkCleanCore"]),
    ]
)