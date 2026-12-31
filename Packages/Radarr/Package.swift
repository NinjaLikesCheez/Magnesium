// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "Radarr",
	platforms: [.iOS(.v26), .macOS(.v26), .tvOS(.v26), .visionOS(.v26)],
	products: [
		.library(name: "RadarrAPI", targets: ["RadarrAPI"]),
		.library(name: "RadarrUI", targets: ["RadarrUI"]),
	],
	dependencies: [
		.package(path: "../MagnesiumModule"), .package(path: "../Common"),
		.package(url: "https://github.com/pointfreeco/swift-navigation", from: "2.4.1"),
	],
	targets: [
		.target(name: "RadarrAPI"),
		.testTarget(name: "RadarrAPITests", dependencies: ["RadarrAPI"]),
		.target(
			name: "RadarrUI",
			dependencies: [
				"MagnesiumModule", "RadarrAPI", "Common",
				.product(name: "CommonUI", package: "Common"),
				.product(name: "CommonArrUI", package: "Common"),
				.product(name: "SwiftUINavigation", package: "swift-navigation"),
			],
			resources: [.process("Resources")]
		),
		.testTarget(name: "RadarrUITests", dependencies: ["RadarrUI", "Common", "RadarrAPI", "MagnesiumModule"]),
	]
)
