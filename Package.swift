// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "BrewPeek",
  platforms: [.macOS(.v12)],
  products: [
    .executable(name: "BrewPeek", targets: ["BrewPeek"]),
    .executable(name: "BrewPeekHelper", targets: ["BrewPeekHelper"]),
    .executable(name: "BrewPeekAskpass", targets: ["BrewPeekAskpass"]),
  ],
  dependencies: [
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")
  ],
  targets: [
    .target(name: "MenuBarKit"),
    .executableTarget(
      name: "BrewPeekHelper", dependencies: ["MenuBarKit"],
      swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))]
    ),
    .executableTarget(
      name: "BrewPeek",
      dependencies: ["MenuBarKit", .product(name: "Sparkle", package: "Sparkle")],
      path: "BrewPeek",
      exclude: ["Askpass", "Resources", "Web"],
      resources: [.embedInCode("Inventory/PackageCategories.json")],
      swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))],
      linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
    ),
    .testTarget(
      name: "CoreRegressionTests",
      dependencies: ["BrewPeek", "MenuBarKit"],
      path: "Tests/CoreRegressionTests",
      resources: [.copy("Fixtures")]
    ),
    .testTarget(
      name: "SecurityRegressionTests",
      dependencies: ["BrewPeek"],
      path: "Tests/SecurityRegressionTests",
      resources: [.copy("Fixtures")]
    ),
    .testTarget(
      name: "WebRegressionTests",
      dependencies: ["BrewPeek"],
      path: "Tests/WebRegressionTests",
      resources: [.copy("Fixtures")]
    ),
    .executableTarget(
      name: "BrewPeekAskpass",
      path: "BrewPeek/Askpass",
      swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))]
    ),
  ],
  swiftLanguageVersions: [.v5]
)
