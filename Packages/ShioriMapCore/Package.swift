// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ShioriMapCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v15)
    ],
    products: [
        .library(
            name: "ShioriMapCoreSwift",
            targets: ["ShioriMapCoreSwift"]
        ),
        .library(
            name: "ShioriLiveActivityShared",
            targets: ["ShioriLiveActivityShared"]
        )
    ],
    targets: [
        .target(
            name: "ShioriMapCore",
            path: "Sources/ShioriMapCore",
            publicHeadersPath: "include",
            cxxSettings: [
                .headerSearchPath("include"),
                .unsafeFlags(["-O3"], .when(configuration: .release))
            ],
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "ShioriMapCoreSwift",
            dependencies: ["ShioriMapCore"],
            path: "Sources/ShioriMapCoreSwift",
            swiftSettings: [
                .interoperabilityMode(.Cxx)
            ]
        ),
        .target(
            name: "ShioriLiveActivityShared",
            path: "Sources/ShioriLiveActivityShared"
        )
    ],
    cxxLanguageStandard: .cxx20
)
