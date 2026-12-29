import Foundation
import Synchronization
import Testing

@testable import SonarrAPI

private let candidate = #"[{"title":"Orbit","tvdbId":44,"folder":"Orbit (2026)","titleSlug":"orbit"}]"#
private let existing = #"{"id":9,"title":"Orbit","tvdbId":44,"monitored":true}"#
private func fixture(_ reply: @escaping @Sendable (URLRequest) throws -> String) throws -> Client {
	try Client(
		address: "https://example.invalid", key: { UUID().uuidString },
		transport: { request in
			let url = try #require(request.url)
			let raw = url.lastPathComponent == "lookup" ? candidate : try reply(request)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(raw.utf8), response)
		})
}

@Test(arguments: ["daily", "anime"]) func addUsesExplicitSearchFlags(type: String) async throws {
	let client = try fixture { request in
		guard request.httpMethod == "POST" else { return "[]" }
		let data = try #require(request.httpBody)
		let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
		#expect(payload["seriesType"] as? String == type)
		#expect(payload["qualityProfileId"] as? Int == 8)
		#expect(payload["titleSlug"] as? String == "orbit")
		let flags = try #require(payload["addOptions"] as? [String: Any])
		#expect(flags["searchForMissingEpisodes"] as? Bool == (type == "anime"))
		#expect(flags["searchForCutoffUnmetEpisodes"] as? Bool == false)
		return existing
	}
	let hits = try await client.lookup("Orbit")
	let hit = try #require(hits.first)
	var options = AddPreferences()
	#expect(options.missing && options.upgrades)
	options.profileID = 8
	options.missing = type == "anime"
	options.upgrades = false
	let request = AddRequest(hit: hit, options: options, type: type, root: "/shows")
	#expect(request.suggestedPath == "/shows/Orbit (2026)")
	let row = try await client.add(request)
	#expect(row.id == 9)
}

@Test func lostResponseReconcilesAndNeverRepeatsAdd() async throws {
	let writes = Mutex(0)
	let client = try fixture { request in
		if request.httpMethod == "POST" {
			writes.withLock { $0 += 1 }
			throw URLError(.timedOut)
		}
		#expect(request.url?.query == "tvdbId=44")
		return writes.withLock { $0 } == 0 ? "[]" : "[\(existing)]"
	}
	let hits = try await client.lookup("Orbit")
	let hit = try #require(hits.first)
	var options = AddPreferences()
	options.profileID = 8
	let request = AddRequest(hit: hit, options: options, type: "standard", root: "/shows")
	let result = try await client.add(request)
	#expect(result.id == 9)
	_ = try await client.add(request)
	#expect(writes.withLock { $0 } == 1)
}

@Test func deletedProfileReturnsValidationWithoutReplaying() async throws {
	let writes = Mutex(0)
	let client = try Client(
		address: "https://example.invalid", key: { UUID().uuidString },
		transport: { request in
			let url = try #require(request.url)
			let add = request.httpMethod == "POST"
			if add { writes.withLock { $0 += 1 } }
			let body =
				add ? #"[{"propertyName":"qualityProfileId"}]"# : (url.lastPathComponent == "lookup" ? candidate : "[]")
			let response = try #require(
				HTTPURLResponse(url: url, statusCode: add ? 400 : 200, httpVersion: nil, headerFields: nil))
			return (Data(body.utf8), response)
		})
	let hits = try await client.lookup("Orbit")
	let hit = try #require(hits.first)
	var options = AddPreferences()
	options.profileID = 8
	let request = AddRequest(hit: hit, options: options, type: "standard", root: "/shows")
	do {
		_ = try await client.add(request)
		Issue.record("Expected a rejected profile")
	} catch Failure.validation(let fields) {
		#expect(fields.first?.propertyName == "qualityProfileId")
	}
	#expect(writes.withLock { $0 } == 1)
	#expect(request.options.profileID == 8)
}
