// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "Lidarr",
	platforms: [.iOS(.v26), .macOS(.v26), .tvOS(.v26), .visionOS(.v26)],
	products: [
		.library(name: "LidarrAPI", targets: ["LidarrAPI"]),
		.library(name: "LidarrUI", targets: ["LidarrUI"]),
	],
	dependencies: [.package(path: "../MagnesiumModule")],
	targets: [
		.target(name: "LidarrAPI"),
		.target(
			name: "LidarrUI",
			dependencies: ["MagnesiumModule", "LidarrAPI"],
			resources: [.process("Resources")]
		),
	]
)
