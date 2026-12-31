import Foundation

public struct SystemStatus: Decodable, Sendable {
	public let appName: String
	public let version: String
	public let authentication: Authentication?
	public let isLinux: Bool?
	public let isWindows: Bool?
	public let isOsx: Bool?
	public let isDocker: Bool?
	public let isContainerized: Bool?

	public var supportedBuild: Bool {
		let parts = version.split(separator: ".", omittingEmptySubsequences: false)
		return parts.count == 4 && (parts.first == "6" || parts.first == "7")
			&& parts.allSatisfy { part in
				(1...10).contains(part.count) && part.utf8.allSatisfy { (48...57).contains($0) }
			}
	}

	public enum Authentication: String, Decodable, Sendable {
		case none, basic, forms, external, oidc, unknown

		public init(from decoder: any Decoder) throws {
			let value = try decoder.singleValueContainer().decode(String.self)
			self = Self(rawValue: value) ?? .unknown
		}
	}
}
