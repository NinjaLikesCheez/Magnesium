import Foundation

public enum Diagnostic: String, CaseIterable, Sendable {
	case events = "log", application = "log/file", updates = "log/file/update"
	public var clear: SearchCommand {
		switch self {
		case .events: .clearEvents
		case .application: .deleteLogs
		case .updates: .deleteUpdateLogs
		}
	}
	public static func safe(_ text: String) -> String {
		let lower = text.lowercased()
		let blocked = [
			"key", "auth", "pass", "secret", "token", "cookie", "credential", "user", "bearer", "/", "\\", "@", "?", "=",
			"magnet:",
		]
		if blocked.contains(where: lower.contains)
			|| text.range(of: "[a-zA-Z0-9_-]{24,}", options: .regularExpression) != nil {
			return "[redacted]"
		}
		return String(text.prefix(512))
	}
}
extension Client {
	public func events(_ page: Int, level: String) async throws -> Page<Wire> {
		try await get(
			"log",
			query: [
				.init(name: "page", value: String(page)), .init(name: "pageSize", value: "50"),
				.init(name: "sortKey", value: "time"), .init(name: "sortDirection", value: "descending"),
				.init(name: "level", value: level),
			])
	}
}
