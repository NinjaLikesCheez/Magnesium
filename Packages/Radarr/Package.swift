// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "Radarr",
	platforms: [.iOS(.v26), .macOS(.v26), .tvOS(.v26), .visionOS(.v26)],
	products: [
		.library(name: "RadarrAPI", targets: ["RadarrAPI"]),
		.library(name: "RadarrUI", targets: ["RadarrUI"]),
	],
	dependencies: [.package(path: "../MagnesiumModule")],
	targets: [
		.target(name: "RadarrAPI"),
		.testTarget(name: "RadarrAPITests", dependencies: ["RadarrAPI"]),
		.target(
			name: "RadarrUI",
			dependencies: ["MagnesiumModule", "RadarrAPI"],
			resources: [.process("Resources")]
		),
	]
)
