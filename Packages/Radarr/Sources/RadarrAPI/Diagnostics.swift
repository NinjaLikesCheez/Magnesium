public struct HealthCheck: Decodable, Sendable, CustomStringConvertible {
	public enum Severity: String, Sendable, CaseIterable { case error, warning, notice, unknown, ok }
	private let type: String?
	public let source: String?
	public let message: String?
	public var severity: Severity { Severity(rawValue: type ?? "") ?? .unknown }
	public var description: String { "HealthCheck(\(severity.rawValue))" }
}

public struct DiskSpace: Decodable, Sendable, CustomStringConvertible {
	public let path: String?
	public let label: String?
	public let freeSpace: Int64?
	public let totalSpace: Int64?
	public var description: String { "DiskSpace(redacted)" }

	public var hasCapacity: Bool {
		guard let freeSpace, let totalSpace else { return false }
		return totalSpace > 0 && freeSpace >= 0 && freeSpace <= totalSpace
	}
}

extension RadarrClient {
	public func health() async throws -> [HealthCheck] {
		try await get("health")
	}

	public func diskSpace() async throws -> [DiskSpace] {
		try await get("diskspace")
	}
}
