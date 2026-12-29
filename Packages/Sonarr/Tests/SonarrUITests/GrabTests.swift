import Foundation
import SonarrAPI
import Synchronization
import Testing

@Test func grabDoesNotReplayUnconfirmedWrites() async throws {
	let rows = try JSONDecoder().decode(
		[Release].self,
		from: Data(
			"""
			[{"guid":"same","title":"A","indexerId":1,"downloadAllowed":true},
			{"guid":"same","title":"A","indexerId":2,"downloadAllowed":false}]
			""".utf8))
	let calls = Mutex<[Data]>([])
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let body = try #require(request.httpBody)
			calls.withLock { $0.append(body) }
			throw Failure.timeout
		})
	var options = GrabOptions()
	let scope = ReleaseScope.episode(2, 7)
	await #expect(throws: Failure.timeout) { try await client.grab(rows[0], scope: scope, options: options) }
	options.override = true
	await #expect(throws: Failure.invalidResponse) { try await client.grab(rows[1], scope: scope, options: options) }
	options.series = 2
	options.episodes = [7]
	options.quality = 5
	options.languages = [1]
	await #expect(throws: Failure.timeout) { try await client.grab(rows[1], scope: scope, options: options) }
	let bodies = try calls.withLock { $0 }.map { try #require(JSONSerialization.jsonObject(with: $0) as? [String: Any]) }
	#expect(bodies.count == 2)
	#expect(bodies.map { $0["indexerId"] as? Int } == [1, 2])
	#expect(bodies[0]["shouldOverride"] == nil)
	#expect(bodies[1]["shouldOverride"] as? Bool == true)
	#expect(bodies[1]["episodeIds"] as? [Int] == [7])
}
