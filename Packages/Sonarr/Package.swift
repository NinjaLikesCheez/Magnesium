// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "Sonarr",
	platforms: [.iOS(.v26), .macOS(.v26), .tvOS(.v26), .visionOS(.v26)],
	products: [
		.library(name: "SonarrAPI", targets: ["SonarrAPI"]),
		.library(name: "SonarrUI", targets: ["SonarrUI"]),
	],
	dependencies: [
		.package(path: "../MagnesiumModule"), .package(path: "../Common"),
		.package(url: "https://github.com/pointfreeco/swift-navigation", from: "2.4.1"),
	],
	targets: [
		.target(name: "SonarrAPI"),
		.testTarget(name: "SonarrAPITests", dependencies: ["SonarrAPI"]),
		.testTarget(name: "SonarrUITests", dependencies: ["SonarrUI", "Common", "SonarrAPI"]),
		.target(
			name: "SonarrUI",
			dependencies: [
				"MagnesiumModule", "SonarrAPI", "Common",
				.product(name: "SwiftUINavigation", package: "swift-navigation"),
				.product(name: "CommonUI", package: "Common"),
				.product(name: "CommonArrUI", package: "Common"),
			],
			resources: [.process("Resources")]
		),
	]
)
