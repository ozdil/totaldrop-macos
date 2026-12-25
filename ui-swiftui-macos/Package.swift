// swift-tools-version: 6.0
// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let repoRoot = packageDir.deletingLastPathComponent()
let hasPrebuiltRustFFI = [
    "target/aarch64-apple-darwin/release/libtotaldrop_macos_ffi.a",
    "target/x86_64-apple-darwin/release/libtotaldrop_macos_ffi.a",
].contains { FileManager.default.fileExists(atPath: repoRoot.appendingPathComponent($0).path) }

let buildEnv = ProcessInfo.processInfo.environment
let forbidCodeQLLinkStubs = buildEnv["TOTALDROP_FORBID_CODEQL_LINK_STUBS"] == "1"
let requestedCodeQLLinkStubs =
    buildEnv["CODEQL_ACTION_INIT_HAS_RUN"] == "true"
    || buildEnv["CODEQL_EXTRACTOR_SWIFT_ROOT"] != nil
    || buildEnv["TOTALDROP_CODEQL_LINK_STUBS"] == "1"
let enableCodeQLLinkStubs =
    requestedCodeQLLinkStubs && !forbidCodeQLLinkStubs && !hasPrebuiltRustFFI

let package = Package(
    name: "TotalDropMac",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .executable(
            name: "TotalDropMac",
            targets: ["TotalDropMac"]
        ),
        .executable(
            name: "FinderShareExtension",
            targets: ["FinderShareExtension"]
        ),
    ],
    targets: [
        .target(
            name: "CTotalDropMacFFI",
            path: "Sources/CTotalDropMacFFI",
            publicHeadersPath: "include",
            cSettings: enableCodeQLLinkStubs
                ? [.define("TOTALDROP_CODEQL_LINK_STUBS", to: "1")]
                : []
        ),
        .executableTarget(
            name: "TotalDropMac",
            dependencies: ["CTotalDropMacFFI"],
            path: "Sources/TotalDropMac",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("IOKit"),
                .linkedFramework("Vision"),
                .linkedFramework("CoreImage"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("Security"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .target(
            name: "FinderShareHandoff",
            path: "Sources/FinderShareHandoff",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ],
            linkerSettings: [
                .linkedFramework("Foundation"),
            ]
        ),
        .executableTarget(
            name: "FinderShareExtension",
            dependencies: ["CTotalDropMacFFI", "FinderShareHandoff"],
            path: "Sources/FinderShareExtension",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("Security"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .testTarget(
            name: "TotalDropMacTests",
            dependencies: ["TotalDropMac", "CTotalDropMacFFI", "FinderShareHandoff"],
            path: "Tests/TotalDropMacTests",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
