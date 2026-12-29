import Foundation

public struct HostStatus: Decodable, Sendable {
	public let version: String
	public let instanceName, branch, buildTime, startTime, runtimeName, runtimeVersion, osName, osVersion: String?
	public let databaseType, databaseVersion, startupPath, appData, packageVersion, packageAuthor: String?
	public let packageUpdateMechanism, packageUpdateMechanismMessage: String?
	public let isDocker: Bool?
	public var started: Date? {
		guard let startTime else { return nil }
		return try? Date.ISO8601FormatStyle(includingFractionalSeconds: startTime.contains(".")).parse(startTime)
	}
}
public struct HealthNotice: Decodable, Sendable {
	public let source, type, message: String
	private let wikiUrl: String?
	public var documentation: URL? {
		guard let wikiUrl, let url = URL(string: wikiUrl), url.scheme == "https",
			url.host == "wiki.servarr.com", url.user == nil, url.password == nil, url.port == nil, url.query == nil
		else { return nil }
		return url
	}
}
public struct Mount: Decodable, Sendable {
	public let path: String
	public let label: String?
	public let freeSpace, totalSpace: Int64
	public var available: Bool { totalSpace > 0 && freeSpace >= 0 && freeSpace <= totalSpace }
}

extension Client {
	public func hostStatus() async throws -> HostStatus { try await decode(.getSystemStatus()) }
	public func health() async throws -> [HealthNotice] { try await decode(.getHealth()) }
	public func storage() async throws -> [Mount] { try await decode(.getDiskSpace()) }
}
