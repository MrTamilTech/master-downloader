// swift-tools-version:6.0
import PackageDescription

let brew = "/opt/homebrew"

let package = Package(
    name: "MasterDL",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "MasterDL", targets: ["MasterDL"]),
        .executable(name: "masterdl-cli", targets: ["masterdl-cli"]),
    ],
    targets: [
        // libtorrent (C++) behind a small C interface.
        .target(
            name: "CTorrent",
            path: "Sources/CTorrent",
            cxxSettings: [
                // Must match libtorrent-rasterbar.pc exactly (ABI-relevant defines).
                .unsafeFlags(["-std=c++17", "-fexceptions", "-I\(brew)/include",
                              "-DTORRENT_LINKING_SHARED", "-DBOOST_ASIO_NO_DEPRECATED", "-DBOOST_SYSTEM_USE_UTF8",
                              "-DTORRENT_ABI_VERSION=2", "-DTORRENT_USE_OPENSSL", "-DTORRENT_USE_LIBCRYPTO",
                              "-DTORRENT_SSL_PEERS", "-DOPENSSL_NO_SSL2", "-DOPENSSL_NO_SSL3", "-DOPENSSL_NO_TLS1",
                              "-DOPENSSL_NO_TLS1_1", "-DOPENSSL_NO_DTLS1", "-Wno-deprecated-declarations"]),
            ],
            linkerSettings: [
                .unsafeFlags(["-L\(brew)/lib", "-ltorrent-rasterbar", "-lssl", "-lcrypto", "-lc++", "-Xlinker", "-rpath", "-Xlinker", "\(brew)/lib"]),
            ]
        ),
        .target(
            name: "MasterCore",
            dependencies: ["CTorrent"],
            path: "Sources/MasterCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "MasterDL",
            dependencies: ["MasterCore"],
            path: "Sources/MasterDL",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            // The CLI + MCP server. Named differently from "MasterDL" because the disk is case-insensitive.
            name: "masterdl-cli",
            path: "Sources/MasterCLI",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MasterCoreTests",
            dependencies: ["MasterCore"],
            path: "Tests/MasterCoreTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
