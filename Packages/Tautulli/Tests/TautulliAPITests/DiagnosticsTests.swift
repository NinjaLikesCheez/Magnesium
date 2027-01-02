import Foundation
import Testing

@testable import TautulliAPI

@Suite struct DiagnosticsTests {
	private func client(_ fixtures: [String: String]) throws -> TautulliClient {
		let connection = try Connection(address: "https://example.invalid", apiKey: "synthetic")
		return TautulliClient(connection: connection) { request in
			let url = try #require(request.url)
			#expect(request.httpMethod == "GET")
			let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
			let params = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
			let command = try #require(params["cmd"])
			let data = try #require(fixtures[command])
			switch command {
			case "get_logs":
				#expect(params["end"] == "200")
				#expect(params["order"] == "desc")
			case "get_plex_log":
				#expect(params["window"] == "200")
				#expect(params["logfile"] == "Plex Media Server")
			case "get_notification_log", "get_newsletter_log":
				#expect(params["length"] == "200")
				#expect(params["order_dir"] == "desc")
			default: break
			}
			let body = #"{"response":{"result":"success","data":\#(data)}}"#
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(body.utf8), response)
		}
	}

	@Test func independentServiceChecks() async throws {
		let api = try client([
			"get_tautulli_info": #"{"tautulli_version":"v2.14.0"}"#,
			"server_status": #"{"connected":false}"#,
			"get_pms_update": #"{"update_available":true,"version":"1.30.0.1-abcdef"}"#,
			"update_check": #"{"update":false,"latest_release":"private"}"#,
		])
		#expect(try await api.diagnosticStatus(.tautulli).installed == "v2.14.0")
		#expect(try await api.diagnosticStatus(.plex).online == false)
		#expect(try await api.diagnosticUpdate(.plex).release == "1.30.0.1")
		#expect(try await api.diagnosticUpdate(.tautulli).available == false)
	}

	@Test func malformedLinesAndSensitiveContent() async throws {
		let api = try client([
			"get_logs": #"""
			[null,{}, {"time":"2026-03-01 10:11:12 ","loglevel":"WARNING","msg":"private?token=sample"},
			{"time":"invalid","loglevel":"ERROR"}, {"time":"2026-03-01 10:11:12","loglevel":"private"}]
			"""#,
			"get_plex_log": #"""
			{"data":[["","","private"],["Mar 01, 2026 10:11:12.123","ERROR","/private"],
			["Mar 01, 2026 10:11:13","INFO","private"]]}
			"""#,
		])
		let logs = try await api.diagnosticLogs(.tautulli)
		let plex = try await api.diagnosticLogs(.plex)
		#expect(logs.map(\.level) == [.warning])
		#expect(plex.map(\.level) == [.info, .error])
		#expect(!String(reflecting: logs + plex).contains("private"))
	}

	@Test func oversizedLogAndUnavailableVersion() async throws {
		let line = #"{"time":"2026-03-01 10:11:12","loglevel":"INFO"}"#
		let rows = Array(repeating: line, count: 210).joined(separator: ",")
		let api = try client(["get_logs": "[\(rows)]", "get_pms_update": "{}"])
		let logs = try await api.diagnosticLogs(.tautulli)
		#expect(logs.count == 200)
		await #expect(throws: TautulliError.malformed) { try await api.diagnosticUpdate(.plex) }
	}

	@Test func maskedAttemptsAndDisabledAgents() async throws {
		let api = try client([
			"get_notifiers": #"[{"id":2,"agent_name":"email","active":0,"friendly_name":"private"}]"#,
			"get_notification_log": #"""
			{"data":[{"id":1,"timestamp":100,"notifier_id":2,"success":0,"body_text":"token=private"},
			{"id":1,"timestamp":100,"notifier_id":2,"success":0},
			{"id":2,"timestamp":100,"notifier_id":2,"success":"failed token=private"}]}
			"""#,
			"get_newsletters": "[]", "get_newsletter_log": #"{"data":[]}"#,
		])
		let agents = try await api.diagnosticAgents(.notifications)
		let attempts = try await api.diagnosticAttempts(.notifications)
		#expect(agents.first?.active == false)
		#expect(attempts.map(\.id) == [1, 2])
		#expect(attempts.map(\.success) == [false, nil])
		#expect(!String(reflecting: (agents, attempts)).contains("private"))
		#expect(try await api.diagnosticAgents(.newsletters).isEmpty)
		#expect(try await api.diagnosticAttempts(.newsletters).isEmpty)
	}
}
