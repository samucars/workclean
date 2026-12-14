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
        // Menu bar app (AppKit only, no SwiftUI, to keep memory low).
        .executableTarget(name: "WorkCleanBar", dependencies: ["WorkCleanCore"]),
        // Depends on the tool too: its argument parsing is tested directly and
        // the built binary is run against fixtures.
        .testTarget(name: "WorkCleanCoreTests", dependencies: ["WorkCleanCore", "workclean"]),
    ]
)
