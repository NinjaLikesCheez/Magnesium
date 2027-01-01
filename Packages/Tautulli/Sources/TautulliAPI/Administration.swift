import Foundation

package enum MonitoringDirectory: CaseIterable, Sendable {
	case viewers, libraries

	package var read: String { self == .viewers ? "get_users" : "get_libraries_table" }
	fileprivate var key: String { self == .viewers ? "user_id" : "section_id" }
}

package struct MonitoringRow: Identifiable, Hashable, Sendable {
	package let directory: MonitoringDirectory
	package let id: Int
	package let name: String
	package var history: Bool
	private let record: Int
	private let server: String?
	private let username: String?

	fileprivate init?(_ fields: StreamFields, directory: MonitoringDirectory, id: Int) {
		guard let record = fields.integer("row_id"), record > 0,
			let name = directory == .viewers ? fields["friendly_name"] ?? fields["username"] : fields["section_name"],
			let history = fields.flag("keep_history"), fields.flag("is_active") == true,
			fields.flag("is_archived") == false
		else { return nil }
		if directory == .libraries {
			guard fields.flag("deleted_section") == false, fields["server_id"] != nil else { return nil }
		}
		self.id = id
		self.directory = directory
		self.record = record
		self.name = name
		self.history = history
		server = fields["server_id"]
		username = fields["username"]
	}
}

package enum AdministrationAction: Hashable, Sendable {
	case history(MonitoringRow), refresh(MonitoringDirectory), configuration, database

	package var command: String {
		switch self {
		case .history(let row): row.directory == .viewers ? "edit_user" : "edit_library"
		case .refresh(.viewers): "refresh_users_list"
		case .refresh(.libraries): "refresh_libraries_list"
		case .configuration: "backup_config"
		case .database: "backup_db"
		}
	}

	package var directory: MonitoringDirectory? {
		switch self {
		case .history(let row): row.directory
		case .refresh(let directory): directory
		case .configuration, .database: nil
		}
	}
}

private struct DirectoryEntry: Decodable, Sendable {
	let id: Int?
	let row: MonitoringRow?

	init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		let directory: MonitoringDirectory = fields["user_id"] != nil ? .viewers : .libraries
		let value = fields.integer(directory.key)
		id = value
		if let value, value > 0 {
			row = MonitoringRow(fields, directory: directory, id: value)
		} else {
			row = nil
		}
	}
}

private struct LibraryDirectory: Decodable, Sendable {
	let data: [DirectoryEntry]
	let recordsFiltered: Int
}

private struct AdministrationReceipt: Decodable, Sendable {
	init(from decoder: Decoder) throws {
		let fields = try decoder.container(keyedBy: StreamKey.self)
		guard fields.allKeys.isEmpty else { throw TautulliError.malformed }
	}
}

package struct UnsafeMonitoringEdit: Error {}

private struct AdministrationVersion: Decodable, Sendable {
	let supportsPartialChanges: Bool

	init(from decoder: Decoder) throws {
		guard var version = try StreamFields(decoder)["tautulli_version"] else { throw TautulliError.malformed }
		if version.hasPrefix("v") { version.removeFirst() }
		let parts = version.split(separator: ".", omittingEmptySubsequences: false)
		guard parts.count == 3, parts.allSatisfy({ part in Int(part).map { String($0) } == String(part) }),
			let minor = Int(parts[1]), let patch = Int(parts[2]), patch >= 0
		else { throw TautulliError.malformed }
		// Tautulli through 2.17.2 resets unspecified options, including guest access.
		supportsPartialChanges = parts[0] == "2" && (minor > 17 || (minor == 17 && patch > 2))
	}
}

extension TautulliClient {
	private func supportsPartialChanges(_ authorized: @escaping @MainActor () -> Bool) async -> Bool {
		let version: AdministrationVersion? = try? await request("get_tautulli_info", authorized: authorized)
		return version?.supportsPartialChanges == true
	}

	package func administrationSupport(authorized: @escaping @MainActor () -> Bool) async throws -> Set<String> {
		let docs: [String: String?] = try await request("docs", authorized: authorized)
		var supported = Set(docs.keys)
		if supported.contains("edit_user") || supported.contains("edit_library") {
			let safe = supported.contains("get_tautulli_info") ? await supportsPartialChanges(authorized) : false
			if !safe {
				supported.subtract(["edit_user", "edit_library"])
			}
		}
		return supported
	}

	package func monitoring(
		_ directory: MonitoringDirectory, authorized: @escaping @MainActor () -> Bool
	) async throws -> [MonitoringRow] {
		let entries: [DirectoryEntry]
		switch directory {
		case .viewers:
			entries = try await request(directory.read, authorized: authorized)
		case .libraries:
			// get_libraries describes Plex, not the monitoring options stored by Tautulli.
			let page: LibraryDirectory = try await request(
				directory.read, parameters: ["start": "0", "length": "1000", "include_archived": "1", "include_deleted": "1"],
				authorized: authorized)
			guard page.recordsFiltered == page.data.count else { throw TautulliError.malformed }
			entries = page.data
		}
		let groups = Dictionary(grouping: entries, by: \.id)
		return entries.compactMap { entry in
			guard groups[entry.id]?.count == 1, entry.row?.directory == directory else { return nil }
			return entry.row
		}
	}

	package func administer(
		_ action: AdministrationAction, authorized: @escaping @MainActor () -> Bool
	) async throws {
		if case .history(let row) = action {
			guard await supportsPartialChanges(authorized) else { throw UnsafeMonitoringEdit() }
			// set_config updates only supplied fields. Never echo guest access, artwork, names or archive flags.
			let message: String = try await request(
				action.command, parameters: [row.directory.key: String(row.id), "keep_history": row.history ? "0" : "1"],
				post: true, authorized: authorized)
			let subject = row.directory == .viewers ? "user" : "library"
			if message == "Failed to update \(subject)." { throw TautulliError.rejected }
			guard message == "Successfully updated \(subject)." else { throw TautulliError.malformed }
		} else {
			let _: AdministrationReceipt = try await request(action.command, post: true, authorized: authorized)
		}
	}
}
