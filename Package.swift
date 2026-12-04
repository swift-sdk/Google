// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Google",
    platforms: [.macOS(.v13)],
    products: [
        // credentials, OAuth, token cache, authorized transport
        .library(name: "Google", targets: ["Google"]),
        // People API: contacts and contact groups
        .library(name: "GoogleContacts", targets: ["GoogleContacts"]),
        // Business Profile: accounts, locations, reviews, review snapshots and performance
        .library(name: "GoogleBusinessProfile", targets: ["GoogleBusinessProfile"]),
        // GA4: Admin (accounts, properties); Data API reports next
        .library(name: "GoogleAnalytics", targets: ["GoogleAnalytics"]),
        // Tag Manager: containers and their published versions (read-only)
        .library(name: "GoogleTagManager", targets: ["GoogleTagManager"]),
        // Google Ads: customers, manager links, GAQL reporting
        .library(name: "GoogleAds", targets: ["GoogleAds"]),
        // Search Console: sites and Search Analytics (read-only)
        .library(name: "GoogleSearchConsole", targets: ["GoogleSearchConsole"]),
        .executable(name: "google", targets: ["GoogleCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swift-lco/Primitives.git", branch: "master"),
        .package(url: "https://github.com/swift-lco/Sensitivity.git", branch: "master"),
        .package(url: "https://github.com/swift-webc/HTTP.git", branch: "master"),
        .package(url: "https://github.com/swift-lco/Milieu.git", branch: "master"),
        .package(url: "https://github.com/swift-lco/Readers.git", branch: "master"),
        .package(url: "https://github.com/swift-lco/Arguments.git", branch: "master"),
        .package(url: "https://github.com/lco-langs/Frame.git", branch: "master"),
        .package(url: "https://github.com/swift-lco/IO.git", branch: "master"),
        .package(url: "https://github.com/swift-lco/Writers.git", branch: "master"),
    ],
    targets: [
        .target(
            name: "Google",
            dependencies: [
                .product(name: "Primitives", package: "Primitives"),
                .product(name: "Sensitivity", package: "Sensitivity"),
                .product(name: "HTTP", package: "HTTP"),
            ],
            path: "Sources/Google"
        ),
        .target(
            name: "GoogleContacts",
            dependencies: [
                "Google",
                .product(name: "Primitives", package: "Primitives"),
            ],
            path: "Sources/GoogleContacts"
        ),
        .target(
            name: "GoogleBusinessProfile",
            dependencies: [
                "Google",
                .product(name: "Primitives", package: "Primitives"),
            ],
            path: "Sources/GoogleBusinessProfile"
        ),
        .target(
            name: "GoogleAnalytics",
            dependencies: [
                "Google",
                .product(name: "Primitives", package: "Primitives"),
            ],
            path: "Sources/GoogleAnalytics"
        ),
        .target(
            name: "GoogleTagManager",
            dependencies: [
                "Google",
                .product(name: "HTTP", package: "HTTP"),
            ],
            path: "Sources/GoogleTagManager"
        ),
        .target(
            name: "GoogleAds",
            dependencies: [
                "Google",
                .product(name: "Primitives", package: "Primitives"),
            ],
            path: "Sources/GoogleAds"
        ),
        .target(
            name: "GoogleSearchConsole",
            dependencies: ["Google"],
            path: "Sources/GoogleSearchConsole"
        ),
        .executableTarget(
            name: "GoogleCLI",
            dependencies: [
                "Google",
                "GoogleContacts",
                "GoogleBusinessProfile",
                "GoogleAnalytics",
                "GoogleTagManager",
                "GoogleAds",
                "GoogleSearchConsole",
                .product(name: "Arguments", package: "Arguments"),
                .product(name: "Milieu", package: "Milieu"),
                .product(name: "Readers", package: "Readers"),
                .product(name: "Frame", package: "Frame"),
                .product(name: "Roots", package: "Frame"),
                .product(name: "IO", package: "IO"),
                .product(name: "Writers", package: "Writers"),
            ],
            path: "Sources/GoogleCLI"
        ),
    ],
    swiftLanguageModes: [.v6]
)

for target in package.targets {
    switch target.type {
    case .regular, .executable, .test, .macro:
        var settings = target.swiftSettings ?? []
        settings.append(.treatAllWarnings(as: .error))
        settings.append(.unsafeFlags(["-continue-building-after-errors"]))
        target.swiftSettings = settings
    case .plugin, .system, .binary:
        break
    @unknown default:
        break
    }
}
