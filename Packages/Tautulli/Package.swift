// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "Tautulli",
	platforms: [.iOS(.v26)],
	products: [
		.library(name: "TautulliAPI", targets: ["TautulliAPI"]),
		.library(name: "TautulliUI", targets: ["TautulliUI"]),
	],
	dependencies: [.package(path: "../MagnesiumModule"), .package(path: "../Common")],
	targets: [
		.target(name: "TautulliAPI"),
		.testTarget(name: "TautulliAPITests", dependencies: ["TautulliAPI"]),
		.target(name: "TautulliUI", dependencies: [
			"TautulliAPI", "MagnesiumModule", "Common", .product(name: "CommonUI", package: "Common"),
		]),
		.testTarget(name: "TautulliUITests", dependencies: ["TautulliUI", "TautulliAPI", "Common", "MagnesiumModule"]),
	]
)
