// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "Prowlarr",
	platforms: [.iOS(.v26), .macOS(.v26), .tvOS(.v26), .visionOS(.v26)],
	products: [
		.library(name: "ProwlarrAPI", targets: ["ProwlarrAPI"]),
		.library(name: "ProwlarrUI", targets: ["ProwlarrUI"]),
	],
	dependencies: [.package(path: "../MagnesiumModule")],
	targets: [
		.target(name: "ProwlarrAPI"),
		.target(
			name: "ProwlarrUI",
			dependencies: ["MagnesiumModule", "ProwlarrAPI"],
			resources: [.process("Resources")]
		),
	]
)
