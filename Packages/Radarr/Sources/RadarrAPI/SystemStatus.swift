import Foundation

public struct SystemStatus: Decodable, Sendable {
	public let appName: String
	public let version: String
	public let authentication: Authentication?

	public enum Authentication: String, Decodable, Sendable {
		case none, basic, forms, external, oidc, unknown

		public init(from decoder: any Decoder) throws {
			let value = try decoder.singleValueContainer().decode(String.self)
			self = Self(rawValue: value) ?? .unknown
		}
	}
}
