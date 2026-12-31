import Foundation
import Testing

@testable import RadarrAPI

@Suite struct RadarrEventTests {
	@Test func splitAndBatchedFramesDiscardBodiesAndUnknownMessages() throws {
		var decoder = HubDecoder()
		let prefix = #"{"type":1,"target":"receiveMessage","arguments":["#
		let movie = #"{"name":"movie","body":{"action":"updated","resource":{"id":7}}}]}"#
		let queue = #"{"name":"queue","body":{"action":"sync"}}]}"#
		let unknown = #"{"name":"other","body":{"action":"sync"}}]}"#
		let separator = "\u{1e}"
		#expect(try decoder.append("{}" + separator + prefix) == [.connected])
		let batch = [movie, prefix + unknown, #"{"type":6}"#, prefix + queue, ""].joined(separator: separator)
		#expect(try decoder.append(batch) == [.movie, .queue])
		#expect(throws: RadarrError.invalidResponse) { try decoder.append(#"{"type":7}"# + separator) }
	}

	@Test func taggedResourcesRejectUnknownActionsAndTargets() throws {
		var decoder = HubDecoder()
		func frame(_ name: String, _ action: String, target: String = "receiveMessage") -> String {
			let argument = #"{"name":"\#(name)","body":{"action":"\#(action)"}}"#
			return #"{"type":1,"target":"\#(target)","arguments":[\#(argument)]}"# + "\u{1e}"
		}
		let batch = [
			"{}\u{1e}", frame("collection", "created"), frame("calendar", "updated"), frame("command", "sync"),
			frame("movie", "deleted"), frame("queue", "unknown"), frame("queue", "sync", target: "other"),
		].joined()
		let events = try decoder.append(batch)
		#expect(events == [.connected, .collection, .calendar, .command, .movie])
		#expect(try decoder.append(frame("tag", "sync")) == [.tag])
	}

	@Test func rejectedHandshakeDoesNotStartSubscription() {
		var decoder = HubDecoder()
		#expect(throws: RadarrError.invalidResponse) { try decoder.append("{\"error\":\"no\"}\u{1e}") }
	}

	@Test(arguments: ["http", "https"])
	func socketUsesInstallationRootAndHeaderOnly(scheme: String) async throws {
		let url = try #require(URL(string: "\(scheme)://fixture.invalid:8123/base/"))
		let transport = EventProbe(scheme: scheme == "https" ? "wss" : "ws")
		let client = try RadarrClient(baseURL: url, apiKey: { "synthetic" }, transport: transport)
		try await client.observeEvents { _ in Issue.record("Unexpected event") }
	}
}

private struct EventProbe: RadarrTransport, RadarrEventTransport {
	let scheme: String
	func send(_ request: URLRequest) async throws -> (Data, URLResponse) { throw RadarrError.transport }

	func listen(_ request: URLRequest, receive: @Sendable (RadarrEvent) async -> Void) async throws {
		let url = try #require(request.url)
		#expect(url.path == "/base/signalr/messages")
		#expect(url.port == 8123)
		#expect(url.query == nil && url.fragment == nil)
		#expect(url.scheme == scheme)
		let authenticated = request.value(forHTTPHeaderField: "X-Api-Key") == "synthetic"
		#expect(authenticated)
	}
}
