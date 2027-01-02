import Foundation
import Testing

@testable import TautulliAPI

@Suite struct AudienceTests {
	private func client(_ reply: @escaping @Sendable ([String: String]) -> String) throws -> TautulliClient {
		let server = try Connection(address: "https://example.invalid", apiKey: "synthetic")
		return TautulliClient(connection: server) { request in
			let url = try #require(request.url)
			let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
			let data = reply(Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") }))
			let body = #"{"response":{"result":"success","data":\#(data)}}"#
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(body.utf8), response)
		}
	}

	@Test func duplicateNamesArchivedMusicAndMissingData() async throws {
		let service = try client { query in
			#expect(query["cmd"] == "get_users_table")
			#expect(query["include_archived"] == "1")
			if query["start"] == "2" { return #"{"recordsFiltered":3,"data":[{"user_id":9,"keep_history":0}]}"# }
			return #"""
				{"recordsFiltered":3,"data":[{"user_id":"7","friendly_name":"Sky","duration":"0","plays":0},
				{"user_id":8,"friendly_name":"Sky","username":"Singer","last_played":"Song","is_archived":1}]}
				"""#
		}
		let users = try await service.audience()
		#expect(users.filter { $0.matches("sky") }.map(\.id) == [7, 8])
		let music = try #require(users.first { $0.matches("singer") })
		#expect(music.archived && music.lastPlay == "Song")
		#expect(music.seconds == nil)
		#expect(users.first?.seconds == 0)
		#expect(users.last?.hidden == true)
	}

	@Test func scopedHistoryAndStats() async throws {
		let service = try client { query in
			#expect(query["user_id"] == "8")
			#expect(query["include_archived"] == "1")
			switch query["cmd"] {
			case "get_history": return #"{"data":[{"user_id":8,"row_id":42,"friendly_name":"New","media_type":"track"}]}"#
			case "get_user_watch_time_stats": return #"[{"query_days":"7","total_time":"0","total_plays":0}]"#
			case "get_user_player_stats": return #"[{"player_name":"Radio","total_plays":4}]"#
			default: Issue.record("Unexpected command"); return "null"
			}
		}
		let page = try await service.audienceHistory(8, start: 0)
		#expect(page.rows.first?.viewer == "New")
		let periods = try await service.audiencePeriods(8)
		#expect(periods.first?.days == 7)
		#expect(periods.first?.seconds == 0)
		let players = try await service.audiencePlayers(8)
		#expect(players.first?.player == "Radio")
	}

	@Test func mismatchedRecordsRejected() async throws {
		let service = try client { _ in #"{"data":[{"user_id":9,"row_id":1}]}"# }
		await #expect(throws: TautulliError.malformed) { _ = try await service.audienceHistory(8, start: 0) }
		await #expect(throws: TautulliError.malformed) { _ = try await service.audienceAccess(8, logins: true, start: 0) }
	}

	@Test(arguments: [
		"::1", "::ffff:10.0.0.1", "fe80::a", "fd00::1", "2001:db8::1", "192.168.1.1", "10.1.1.1",
		"100.64.0.1", "127.0.0.1", "172.31.0.1", "169.254.0.1", "localhost", "8.8.8.8%en0", "224.0.0.1",
	])
	func privateOrInvalidAddressNeverSent(address: String) async throws {
		let service = try client { _ in
			Issue.record("Unexpected request"); return "{}"
		}
		await #expect(throws: TautulliError.malformed) { _ = try await service.audienceLookup(address, ownership: true) }
	}

	@Test func distinctAccessSourcesAndOptionalLookups() async throws {
		let service = try client { query in
			switch query["cmd"] {
			case "get_user_logins": return #"{"data":[{"user_id":"8","row_id":3,"browser":"Web","timestamp":4}]}"#
			case "get_user_ips": return #"{"data":[{"user_id":8,"id":1,"ip_address":"2606:4700:4700::1111"}]}"#
			case "get_geoip_lookup": return "{}"
			case "get_whois_lookup": return #"{"nets":[{"description":"Example"}]}"#
			default: Issue.record("Unexpected command"); return "null"
			}
		}
		let login = try await service.audienceAccess(8, logins: true, start: 0)
		#expect(login.rows.first?.device == "Web")
		let playback = try await service.audienceAccess(8, logins: false, start: 0)
		let address = try #require(playback.rows.first?.address)
		let location = try await service.audienceLookup(address, ownership: false)
		let owner = try await service.audienceLookup(address, ownership: true)
		#expect(location == nil)
		#expect(owner == "Example")
	}
}
