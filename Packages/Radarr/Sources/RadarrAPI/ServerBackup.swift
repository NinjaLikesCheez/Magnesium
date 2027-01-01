import Foundation

package struct ServerBackup: Decodable, Identifiable, Equatable, Sendable, CustomStringConvertible {
	package let id: Int32
	package let name: String?
	private let path: String?
	package let type: String
	package let size: Int64
	package let time: String
	package var description: String { "Radarr backup (redacted)" }

	static func validFilename(_ name: some StringProtocol) -> Bool {
		name.utf8.count <= 255 && name.hasSuffix(".zip") && !name.hasPrefix(".")
			&& name.allSatisfy { $0.isRadarrPathCharacter || $0 == " " }
	}

	package var actionable: Bool {
		guard let name, id > 0, size > 0, !time.isEmpty, ["manual", "scheduled", "update"].contains(type),
			Self.validFilename(name)
		else { return false }
		return path == "/backup/\(type)/\(name)"
	}

	fileprivate func downloadPath() throws -> String {
		guard actionable, let path, size <= BackupArchive.limit else { throw RadarrError.validation }
		return path
	}

	package struct Schedule: Decodable, Equatable, Sendable {
		package var interval: Int
		package var retention: Int
		package var valid: Bool { (1...7).contains(interval) && (1...90).contains(retention) }

		package init(interval: Int, retention: Int) {
			self.interval = interval
			self.retention = retention
		}

		private enum CodingKeys: String, CodingKey {
			case interval = "backupInterval", retention = "backupRetention"
		}
	}

	package struct Job: Decodable, Sendable {
		private let id: Int32
		private let name: String
		private let result: String?
		package let status: RadarrCommand.Status
		package var pending: Bool { status == .queued || status == .started }
		package var successful: Bool { status == .completed && result != "unsuccessful" }

		fileprivate func checked(after previous: Self? = nil) throws -> Self {
			guard name == "Backup", id > 0, previous == nil || previous?.id == id else {
				throw RadarrWriteError.uncertain
			}
			return self
		}

		fileprivate var route: String { "command/\(id)" }
	}
}

extension RadarrClient {
	package func serverBackups() async throws -> [ServerBackup] {
		let rows: [ServerBackup] = try await get("system/backup")
		guard Set(rows.map(\.id)).count == rows.count else { throw RadarrError.invalidResponse }
		return rows
	}

	private func validateBackup(_ row: ServerBackup) async throws {
		guard row.actionable, try await serverBackups().contains(row) else { throw RadarrError.validation }
	}

	package func backupContents(_ row: ServerBackup) async throws -> BackupArchive {
		try await validateBackup(row)
		let data = try await downloadBackup(row.downloadPath())
		guard data.count == row.size else { throw RadarrError.invalidResponse }
		return try BackupArchive(data)
	}

	package func removeBackup(_ row: ServerBackup) async throws {
		try await validateBackup(row)
		try await delete("system/backup/\(row.id)", expectedStatus: 200)
	}

	package func restoreBackup(_ row: ServerBackup) async throws {
		try await validateBackup(row)
		try await adminPost("system/backup/restore/\(row.id)")
	}

	package func restoreArchive(_ archive: BackupArchive) async throws {
		try await uploadBackup(archive.data)
	}

	package func createServerBackup() async throws -> ServerBackup.Job {
		do {
			let job: ServerBackup.Job = try await post("command", body: ["name": "Backup"], expectedStatus: 201)
			return try job.checked()
		} catch RadarrError.http(404) {
			// The controller can enqueue before it resolves the created command.
			throw RadarrWriteError.uncertain
		}
	}

	package func backupProgress(_ job: ServerBackup.Job) async throws -> ServerBackup.Job {
		let next: ServerBackup.Job = try await get(job.route)
		return try next.checked(after: job)
	}

	package func backupSchedule() async throws -> ServerBackup.Schedule {
		let schedule: ServerBackup.Schedule = try await get("config/host")
		guard schedule.valid else { throw RadarrError.invalidResponse }
		return schedule
	}

	package func changeBackupSchedule(_ draft: ServerBackup.Schedule, replacing old: ServerBackup.Schedule) async throws {
		guard draft.valid, draft != old else { throw RadarrError.validation }
		// HostConfig is a replacement, not a patch. Never cache or expose the other fields to the editor.
		var host: [String: FilterValue] = try await get("config/host")
		guard host["id"] == .integer(1), host["backupInterval"] == .integer(old.interval),
			host["backupRetention"] == .integer(old.retention) else { throw RadarrError.validation }
		// A partial GET must not reset unrelated non-nullable host settings to defaults.
		let numbers = ["port", "sslPort", "proxyPort", "logSizeLimit"]
		let flags = ["enableSsl", "proxyEnabled", "proxyBypassLocalAddresses", "analyticsEnabled", "launchBrowser",
			"updateAutomatically", "trustCgnatIpAddresses"]
		let strings = ["bindAddress", "proxyType", "authenticationMethod", "authenticationRequired",
			"certificateValidation", "updateMechanism", "backupFolder"]
		for key in numbers { guard case .integer = host[key] else { throw RadarrError.invalidResponse } }
		for key in flags { guard case .flag = host[key] else { throw RadarrError.invalidResponse } }
		for key in strings { guard case .text = host[key] else { throw RadarrError.invalidResponse } }
		host.removeValue(forKey: "apiKey")
		host["backupInterval"] = .integer(draft.interval)
		host["backupRetention"] = .integer(draft.retention)
		let saved: ServerBackup.Schedule = try await put("config/host/1", body: host, expectedStatus: 202)
		guard saved == draft else { throw RadarrWriteError.uncertain }
	}
}
