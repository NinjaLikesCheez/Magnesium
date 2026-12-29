// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "Sonarr",
	platforms: [.iOS(.v26), .macOS(.v26), .tvOS(.v26), .visionOS(.v26)],
	products: [
		.library(name: "SonarrAPI", targets: ["SonarrAPI"]),
		.library(name: "SonarrUI", targets: ["SonarrUI"]),
	],
	dependencies: [.package(path: "../MagnesiumModule"), .package(path: "../Common")],
	targets: [
		.target(name: "SonarrAPI"),
		.testTarget(name: "SonarrAPITests", dependencies: ["SonarrAPI"]),
		.testTarget(name: "SonarrUITests", dependencies: ["SonarrUI", "Common", "SonarrAPI"]),
		.target(
			name: "SonarrUI",
			dependencies: [
				"MagnesiumModule", "SonarrAPI", "Common",
				.product(name: "CommonUI", package: "Common", condition: .when(platforms: [.iOS, .visionOS])),
			],
			resources: [.process("Resources")]
		),
	]
)
