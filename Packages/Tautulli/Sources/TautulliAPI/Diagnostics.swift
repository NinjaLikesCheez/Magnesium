import Foundation

package enum DiagnosticService: CaseIterable, Sendable {
	case tautulli, plex
}

package struct DiagnosticStatus: Decodable, Sendable {
	package let online: Bool?
	package let installed: String?

	package init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		installed = diagnosticVersion(fields["tautulli_version"])
		online = fields.flag("connected")
	}
}

private func diagnosticVersion(_ raw: String?) -> String? {
	guard let raw, raw.utf8.count <= 64 else { return nil }
	let version = String(raw.prefix { $0 != "-" })
	let digits = version.hasPrefix("v") ? version.dropFirst() : version[...]
	let parts = digits.split(separator: ".", omittingEmptySubsequences: false)
	guard (2...4).contains(parts.count),
		parts.allSatisfy({ part in
			(1...6).contains(part.count) && part.utf8.allSatisfy { (48...57).contains($0) }
		})
	else { return nil }
	return version
}

package struct DiagnosticUpdate: Sendable {
	package let available: Bool
	package let release: String?
}

private struct UpdateReply: Decodable, Sendable {
	let tautulli: Bool?
	let plex: Bool?
	let latest: String?
	let version: String?

	init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		tautulli = fields.flag("update")
		plex = fields.flag("update_available")
		latest = diagnosticVersion(fields["latest_release"])
		version = diagnosticVersion(fields["version"])
	}
}

package struct DiagnosticLine: Sendable {
	package enum Level: String, CaseIterable, Sendable {
		case critical = "CRITICAL", error = "ERROR", warning = "WARNING", info = "INFO"
		case debug = "DEBUG", verbose = "VERBOSE", trace = "TRACE"
	}

	package let date: Date
	package let level: Level
}

// Keep only typed metadata. Free text can contain credentials even after server-side sanitization.
private struct LogWindow: Decodable, Sendable {
	let lines: [DiagnosticLine]

	init(from decoder: Decoder) throws {
		let plex = (try? decoder.container(keyedBy: StreamKey.self))
		var rows = try plex?.nestedUnkeyedContainer(forKey: StreamKey("data")) ?? decoder.unkeyedContainer()
		let formatter = DateFormatter()
		formatter.locale = Locale(identifier: "en_US_POSIX")
		formatter.dateFormat = plex == nil ? "yyyy-MM-dd HH:mm:ss" : "MMM dd, yyyy HH:mm:ss"
		var result: [DiagnosticLine] = []
		while !rows.isAtEnd && rows.currentIndex < 200 {
			let row = try rows.superDecoder()
			let time: String
			let severity: String
			if plex != nil {
				guard var parts = try? row.unkeyedContainer(), let stamp = try? parts.decode(String.self),
					let level = try? parts.decode(String.self)
				else { continue }
				time = String(stamp.prefix { $0 != "." })
				severity = level
			} else {
				guard let fields = try? StreamFields(row), let stamp = fields["time"],
					let level = fields["loglevel"]
				else { continue }
				time = stamp
				severity = level
			}
			let normalized = severity.uppercased()
			guard let level = DiagnosticLine.Level(rawValue: normalized == "WARN" ? "WARNING" : normalized),
				time.utf8.count <= 32, let date = formatter.date(from: time)
			else { continue }
			result.append(DiagnosticLine(date: date, level: level))
		}
		// Plex tails are oldest-first. Tautulli was explicitly requested newest-first.
		if plex != nil { result.reverse() }
		lines = result
	}
}

package enum DiagnosticChannel: CaseIterable, Sendable {
	case notifications, newsletters
}

package struct DiagnosticAgent: Identifiable, Decodable, Sendable {
	package let id: Int
	package let kind: String?
	package let active: Bool?

	package init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		guard let identifier = fields.integer("id") else { throw TautulliError.malformed }
		id = identifier
		active = fields.flag("active")
		// Never display user-specified labels, recipient names or unknown agent strings.
		let known = [
			"email", "discord", "telegram", "slack", "webhook", "pushover", "pushbullet", "browser", "gotify",
			"ifttt", "scripts", "remoteapp", "ntfy", "twitter", "groupme", "join", "xbmc", "recently_added",
		]
		kind = known.first { $0 == fields["agent_name"]?.lowercased() }
	}
}

package struct DiagnosticAttempt: Identifiable, Sendable {
	package let id: Int
	package let agentID: Int?
	package let date: Date
	package let success: Bool?
}

private struct AttemptWindow: Decodable, Sendable {
	let attempts: [DiagnosticAttempt]

	init(from decoder: Decoder) throws {
		let container = try decoder.container(keyedBy: StreamKey.self)
		var rows = try container.nestedUnkeyedContainer(forKey: StreamKey("data"))
		var seen = Set<Int>()
		var result: [DiagnosticAttempt] = []
		while !rows.isAtEnd && rows.currentIndex < 200 {
			let row = try rows.superDecoder()
			guard let fields = try? StreamFields(row), let identifier = fields.integer("id"),
				let stamp = fields.integer("timestamp"), stamp < 253_402_300_800,
				seen.insert(identifier).inserted
			else { continue }
			result.append(
				DiagnosticAttempt(
					id: identifier, agentID: fields.integer("notifier_id") ?? fields.integer("newsletter_id"),
					date: Date(timeIntervalSince1970: Double(stamp)), success: fields.flag("success")))
		}
		attempts = result
	}
}

extension TautulliClient {
	package func diagnosticStatus(_ service: DiagnosticService) async throws -> DiagnosticStatus {
		try await request(service == .plex ? "server_status" : "get_tautulli_info")
	}

	package func diagnosticUpdate(_ service: DiagnosticService) async throws -> DiagnosticUpdate {
		let reply: UpdateReply = try await request(service == .plex ? "get_pms_update" : "update_check")
		guard let available = service == .plex ? reply.plex : reply.tautulli else { throw TautulliError.malformed }
		return DiagnosticUpdate(available: available, release: service == .plex ? reply.version : reply.latest)
	}

	package func diagnosticLogs(_ service: DiagnosticService) async throws -> [DiagnosticLine] {
		let window: LogWindow
		switch service {
		case .plex:
			window = try await request("get_plex_log", parameters: ["logfile": "Plex Media Server", "window": "200"])
		case .tautulli:
			window = try await request("get_logs", parameters: ["start": "0", "end": "200", "order": "desc"])
		}
		return window.lines
	}

	package func diagnosticAgents(_ channel: DiagnosticChannel) async throws -> [DiagnosticAgent] {
		let agents: [DiagnosticAgent] = try await request(channel == .newsletters ? "get_newsletters" : "get_notifiers")
		var seen = Set<Int>()
		return agents.filter { seen.insert($0.id).inserted }
	}

	package func diagnosticAttempts(_ channel: DiagnosticChannel) async throws -> [DiagnosticAttempt] {
		let window: AttemptWindow = try await request(
			channel == .newsletters ? "get_newsletter_log" : "get_notification_log",
			parameters: ["start": "0", "length": "200", "order_column": "timestamp", "order_dir": "desc"])
		return window.attempts
	}
}
