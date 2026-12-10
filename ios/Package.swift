// swift-tools-version:5.10
// Linux build of the app's service layer (ios/FamilyApp/Services) for integration tests against a
// local Supabase stack. The app itself is built by XcodeGen (project.yml); this package is only for CI.
import PackageDescription

let package = Package(
    name: "FamilyAppServices",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../FamilyCore"),
        .package(url: "https://github.com/supabase/supabase-swift", from: "2.55.0"),
        .package(url: "https://github.com/apple/swift-crypto", from: "3.0.0"),
    ],
    targets: [
        .target(
            name: "AppServices",
            dependencies: ["FamilyCore", .product(name: "Supabase", package: "supabase-swift")],
            path: ".",
            exclude: ["FamilyApp/Services/SessionStorage.swift", "FamilyApp/Services/VaultKeychain.swift",
                      "FamilyApp/App", "FamilyApp/Features", "FamilyApp/Resources", "FamilyAppTests", "FamilyAppUITests",
                      "IntegrationTests", "Config", "project.yml"],
            sources: ["FamilyApp/Services", "LinuxSupport"]
        ),
        .testTarget(
            name: "IntegrationTests",
            dependencies: ["AppServices", "FamilyCore", .product(name: "Crypto", package: "swift-crypto")],
            path: "IntegrationTests"
        ),
    ]
)
