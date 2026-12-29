import Foundation
import SonarrAPI
import Testing

@testable import SonarrUI

@MainActor @Test func pingIsNotAuthenticationAndSnapshotsFailIndependently() async throws {
	let client = try Client(
		address: "https://example.invalid/sonarr", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			let code: Int
			let json: String
			switch url.path {
			case "/sonarr/ping":
				#expect(request.value(forHTTPHeaderField: "X-Api-Key") == nil)
				code = 200
				json = #"{"status":"OK"}"#
			case "/sonarr/api/v3/system/status": code = 401; json = "{}"
			case "/sonarr/api/v3/health":
				code = 200
				json = #"[{"source":"Disk","type":"warning","message":"Offline","wikiUrl":"https://wrong.invalid"}]"#
			default: code = 503; json = "{}"
			}
			let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
			return (Data(json.utf8), response)
		})
	try await client.ping()
	await #expect(throws: Failure.key) { try await client.hostStatus() }
	let disks = ServerSnapshot<[Mount]>()
	await disks.refresh {
		try JSONDecoder().decode([Mount].self, from: Data(#"[{"path":"/","totalSpace":0,"freeSpace":0}]"#.utf8))
	}
	let date = disks.fetched
	await disks.refresh { try await client.storage() }
	#expect(disks.problem != nil && disks.fetched == date)
	#expect(disks.value?.first?.available == false)
	let health = ServerSnapshot<[HealthNotice]>()
	await health.refresh { try await client.health() }
	#expect(health.value?.count == 1)
	#expect(health.value?.first?.documentation == nil)
	await health.refresh { [] }
	#expect(health.value?.isEmpty == true)
}
