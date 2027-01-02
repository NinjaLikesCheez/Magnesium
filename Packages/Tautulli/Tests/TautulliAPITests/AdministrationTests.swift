import Foundation
import Testing

@testable import TautulliAPI

@Suite @MainActor struct AdministrationTests {
	private static let viewer =
		#"{"row_id":8,"user_id":"4","friendly_name":"Sky","is_active":1,"is_archived":0,"keep_history":1}"#
	private static let library = """
		{"row_id":6,"section_id":7,"section_name":"Shorts","is_active":1,"is_archived":0,
		"deleted_section":0,"keep_history":"0","server_id":"sample"}
		"""

	private func client(_ data: String, forms: [String] = []) throws -> TautulliClient {
		let connection = try Connection(address: "https://example.invalid", apiKey: "fixture")
		return TautulliClient(connection: connection) { request in
			let url = try #require(request.url)
			if url.query == "cmd=get_tautulli_info" {
				let version = #"{"response":{"result":"success","data":{"tautulli_version":"v2.19.0"}}}"#
				let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
				return (Data(version.utf8), try #require(http))
			}
			if !forms.isEmpty {
				#expect(request.httpMethod == "POST")
				#expect(url.query == nil)
				let bytes = try #require(request.httpBody)
				let body = try #require(String(data: bytes, encoding: .utf8))
				#expect(body.components(separatedBy: "&").sorted() == forms.sorted())
			} else {
				#expect(request.httpMethod == "GET")
			}
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(#"{"response":{"result":"success","data":\#(data)}}"#.utf8), response)
		}
	}

	@Test func onlyHistoryIsSent() async throws {
		let users = try await client("[\(Self.viewer)]").monitoring(.viewers) { true }
		let page = try client(#"{"recordsFiltered":1,"data":[\#(Self.library)]}"#)
		let libraries = try await page.monitoring(.libraries) { true }
		let viewer = try #require(users.first)
		let library = try #require(libraries.first)
		let userEdit = try client(
			#""Successfully updated user.""#, forms: ["cmd=edit_user", "user_id=4", "keep_history=0"])
		let libraryEdit = try client(
			#""Successfully updated library.""#, forms: ["cmd=edit_library", "section_id=7", "keep_history=1"])
		try await userEdit.administer(.history(viewer)) { true }
		try await libraryEdit.administer(.history(library)) { true }
	}

	@Test func ambiguousAndInactiveTargetsAreExcluded() async throws {
		let inactive = Self.viewer.replacingOccurrences(of: #""is_active":1"#, with: #""is_active":0"#)
		let rows = try await client("[\(Self.viewer),\(inactive),{}]").monitoring(.viewers) { true }
		#expect(rows.isEmpty)
		let stale = try await client("[\(inactive)]").monitoring(.viewers) { true }
		#expect(stale.isEmpty)
	}

	@Test func onlyAdvertisedCommandsAreAvailable() async throws {
		let host = try client(#"{"backup_db":"Backup","edit_user":"Edit"}"#)
		let permissions = try await host.administrationSupport { true }
		#expect(permissions.contains("backup_db"))
		#expect(!permissions.contains("backup_config"))
		#expect(!permissions.contains("edit_user"))
	}

	@Test func revokedBackupAtHandoff() async throws {
		let connection = try Connection(address: "https://example.invalid", apiKey: "fixture")
		let host = TautulliClient(connection: connection) { _ in
			Issue.record("An unauthorized backup reached the transport")
			throw CancellationError()
		}
		do {
			try await host.administer(.database) { false }
			Issue.record("Authorization was ignored")
		} catch is TautulliClient.AuthorizationExpired {}
	}

	@Test func databaseBackupSendsOnlyCommand() async throws {
		try await client("{}", forms: ["cmd=backup_db"]).administer(.database) { true }
	}

	@Test func listRefreshDoesNotScanPlex() async throws {
		try await client("{}", forms: ["cmd=refresh_users_list"]).administer(.refresh(.viewers)) { true }
		try await client("{}", forms: ["cmd=refresh_libraries_list"]).administer(.refresh(.libraries)) { true }
	}
}
