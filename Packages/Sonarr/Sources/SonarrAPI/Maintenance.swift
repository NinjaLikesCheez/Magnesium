import Foundation

public enum Maintenance: String, Sendable, CaseIterable {
	case refreshDownloads = "RefreshMonitoredDownloads"
	case messaging = "MessagingCleanup"
	case updates = "ApplicationUpdateCheck"
	case mapping = "UpdateSceneMapping"
	case health = "CheckHealth"
	case series = "RefreshSeries"
	case housekeeping = "Housekeeping"
	case recycle = "CleanUpRecycleBin"
	case lists = "ImportListSync"
	case backup = "Backup"
	case feeds = "RssSync"

	public var impact: String {
		switch self {
		case .recycle: "Permanently remove eligible items from the recycle bin."
		case .messaging: "Remove expired command records."
		case .housekeeping: "Clean up stale database records and unused data."
		case .series: "Refresh metadata and potentially scan files for every series."
		case .lists: "Synchronize import lists. Configured rules may add or remove series and files."
		case .feeds: "Check feeds. Eligible releases may start downloading."
		case .refreshDownloads: "Process tracked downloads. This can import or move files."
		case .mapping: "Refresh series aliases and scene mappings."
		case .updates: "Check the configured branch for available updates."
		case .backup: "Create a backup on the server. Retention rules may prune older backups."
		case .health: "Check the server for health warnings."
		}
	}
}

public struct ScheduledJob: Decodable, Identifiable, Sendable {
	public let id, interval: Int
	public let name, taskName: String
	public let lastExecution, lastStartTime, nextExecution, lastDuration: String?
	public var operation: Maintenance? { Maintenance(rawValue: taskName) }
	public func state(at now: Date) -> String {
		if interval <= 0 { return "Disabled" }
		if lastExecution == nil || lastExecution?.hasPrefix("0001-") == true { return "Never run" }
		if let nextExecution {
			let format = Date.ISO8601FormatStyle(includingFractionalSeconds: nextExecution.contains("."))
			if let next = try? format.parse(nextExecution), next < now { return "Overdue" }
		}
		return "Scheduled"
	}
}

extension Client {
	public func scheduledJobs() async throws -> [ScheduledJob] { try await decode(.getSystemTask()) }
}
