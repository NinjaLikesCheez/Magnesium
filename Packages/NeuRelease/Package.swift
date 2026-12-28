// swift-tools-version: 6.2
import PackageDescription

let package = Package(
	name: "NeuRelease",
	platforms: [.iOS(.v26), .macOS(.v26), .tvOS(.v26), .visionOS(.v26)],
	products: [
		.library(name: "NeuRelease", targets: ["NeuRelease"])
	],
	targets: [
		.target(
			name: "CPCRE2",
			path: "Vendor/PCRE2",
			cSettings: [
				.define("HAVE_CONFIG_H"),
				.define("PCRE2_CODE_UNIT_WIDTH", to: "8"),
				.define("SUPPORT_PCRE2_8"),
				.define("SUPPORT_UNICODE"),
			]
		),
		.target(
			name: "CNeuRelease",
			dependencies: ["CPCRE2"],
			path: "Vendor/NeuRelease",
			cxxSettings: [.headerSearchPath("src")]
		),
		.target(
			name: "NeuRelease",
			dependencies: ["CNeuRelease"],
			resources: [.copy("Resources")]
		),
		.testTarget(name: "NeuReleaseTests", dependencies: ["NeuRelease"]),
	],
	cxxLanguageStandard: .cxx2b
)
