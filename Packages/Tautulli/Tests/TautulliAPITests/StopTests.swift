import Foundation
import Testing

@testable import TautulliAPI

@Suite struct StopTests {
	private static let row = """
		{"session_key":4,"session_id":"original","rating_key":7,"user_id":3,"machine_id":"tv",
		"friendly_name":"Alex","player":"TV","title":"Paper","state":"playing"}
		"""

	private actor Fixture {
		var calls: [String] = []
		let scenario: String
		init(_ scenario: String) { self.scenario = scenario }

		func send(_ request: URLRequest) throws -> (Data, URLResponse) {
			let url = try #require(request.url)
			let write = request.httpMethod == "POST"
			calls.append(write ? "stop" : "activity")
			var status = 200
			let data: String
			if write {
				#expect(url.query == nil)
				let bytes = try #require(request.httpBody)
				let body = try #require(String(data: bytes, encoding: .utf8))
				#expect(body.contains("cmd=terminate_session"))
				#expect(body.contains("session_id=original"))
				#expect(body.contains("session_key=4"))
				#expect(body.contains("message=A%2BB%26C"))
				if scenario == "timeout" { throw URLError(.timedOut) }
				if scenario == "denied" { status = 403 }
				data = "null"
			} else {
				#expect(url.query == "cmd=get_activity")
				var row = StopTests.row
				if scenario == "reuse" { row = row.replacingOccurrences(of: "original", with: "replacement") }
				if scenario == "ended" || calls.count > 1 { row = "" }
				if scenario == "uncertain", calls.count > 1 {
					row = StopTests.row.replacingOccurrences(of: "playing", with: "unexpected")
				}
				data = #"{"sessions":[\#(row)]}"#
			}
			let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
			return (Data(#"{"response":{"result":"success","data":\#(data)}}"#.utf8), response)
		}
	}

	@MainActor @Test func revokedAtHandoff() async throws {
		let fixture = Fixture("success")
		let connection = try Connection(address: "https://example.invalid", apiKey: "fixture")
		let client = TautulliClient(connection: connection) { try await fixture.send($0) }
		let stream = try JSONDecoder().decode(LiveStream.self, from: Data(Self.row.utf8))
		let action = StreamStop()
		var checks = 0
		await action.submit(stream, message: "", client: client) {
			checks += 1
			return checks < 3
		}
		#expect(action.outcome == .notSent)
		#expect(await fixture.calls == ["activity"])
	}

	@MainActor @Test(arguments: ["reuse", "ended", "timeout", "denied", "cancel", "success", "uncertain"])
	func oneConfirmedAttempt(_ scenario: String) async throws {
		let fixture = Fixture(scenario)
		let connection = try Connection(address: "https://example.invalid", apiKey: "fixture")
		let client = TautulliClient(connection: connection) { try await fixture.send($0) }
		let stream = try JSONDecoder().decode(LiveStream.self, from: Data(Self.row.utf8))
		let action = StreamStop()
		let first = Task { await action.submit(stream, message: "A+B&C", client: client) { scenario != "cancel" } }
		await Task.yield()
		await action.submit(stream, message: "A+B&C", client: client) { scenario != "cancel" }
		await first.value
		let expected: StreamStop.Outcome =
			switch scenario {
			case "timeout": .unknown
			case "denied": .rejected
			case "cancel": .notSent
			case "reuse", "ended": .ended
			default: .accepted
			}
		#expect(action.outcome == expected)
		if scenario == "success" { #expect(action.stillPlaying == false) }
		if scenario == "uncertain" { #expect(action.stillPlaying == nil) }
		let calls = await fixture.calls
		if scenario == "cancel" {
			#expect(!calls.contains("stop"))
		} else if expected == .ended {
			#expect(calls == ["activity"])
		} else {
			#expect(calls == ["activity", "stop", "activity"])
		}
	}
}
