import Common
import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor OperationsSpy: RadarrTransport {
	private var probe = true
	private let docker: Bool
	private let commands: String
	private let reply: String
	private let code: Int
	private let offline: Bool
	private(set) var writes: [String] = []
	private(set) var checks = 0

	init(docker: Bool = false, commands: String = "[]", reply: String = "", code: Int = 200, offline: Bool = false) {
		self.docker = docker
		self.commands = commands
		self.reply = reply
		self.code = code
		self.offline = offline
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		if probe {
			probe = false
			return try await Probe().send(request)
		}
		let url = try #require(request.url)
		let route = String(url.path.dropFirst("/movies/api/v3/".count))
		let body: String
		var status = 200
		if request.httpMethod == "POST" {
			let payload = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
			writes.append(payload["name"] ?? route)
			if code == 0 { throw URLError(.timedOut) }
			body = reply
			status = code
		} else {
			switch route {
			case "system/status":
				if !writes.isEmpty {
					checks += 1
					if offline { throw URLError(.cannotConnectToHost) }
				}
				let day = writes.isEmpty ? "01" : "02"
				body = #"""
					{"appName":"Radarr","version":"7.1.2.11103","isDocker":\#(docker),"packageUpdateMechanism":"builtIn",
					"startTime":"2026-01-\#(day)T12:00:00Z"}
					"""#
			case "config/host": body = #"{"updateMechanism":"builtIn"}"#
			case "update": body = #"[{"version":"7.1.3.11104","latest":true,"installable":true,"installed":false}]"#
			case "system/task": body = #"[{"id":2,"taskName":"CheckHealth","interval":30}]"#
			case "command": body = commands
			case "command/3": body = #"{"id":3,"name":"CheckHealth","status":"completed","result":"unsuccessful"}"#
			default: throw RadarrError.invalidURL
			}
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct ServerOperationsTests {
	private func configured(_ spy: OperationsSpy) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: InMemoryKeychain(), transport: spy)
		let form = ConnectionForm.Model(session: session)
		form.address = "https://server.invalid/movies"
		form.secret = UUID().uuidString
		await form.test()
		try #require(form.save())
		return session
	}

	@Test func onlyMappedNamesCanRunAndScheduleIsNotInferredFromClock() throws {
		let data = Data(#"""
			[{"id":1,"name":"Check Health","taskName":"FutureTask"},
			{"id":2,"taskName":"CheckHealth","lastExecution":"2099-01-01T00:00:00Z","lastDuration":"-00:00:01"}]
			"""#.utf8)
		let rows = try JSONDecoder().decode([AdminTask].self, from: data)
		#expect(rows[0].maintenance == nil)
		#expect(rows[0].lastExecution == nil)
		#expect(rows[1].maintenance == .health)
		#expect(rows[1].duration == nil)
	}

	@Test func containerCannotInstall() async throws {
		let session = try await configured(OperationsSpy(docker: true))
		defer { withExtendedLifetime(session) {} }
		let model = ServerOperations.Model.shared(session)
		await model.load()
		#expect(model.available != nil)
		#expect(!model.canInstall)
	}

	@Test(arguments: ["ApplicationUpdate", "CheckHealth"])
	func activeJobsPreventOverlap(_ command: String) async throws {
		let spy = OperationsSpy(commands: #"[{"id":1,"name":"\#(command)","status":"started"}]"#)
		let session = try await configured(spy)
		defer { withExtendedLifetime(session) {} }
		let model = ServerOperations.Model.shared(session)
		await model.load()
		#expect(!model.canSubmit)
		#expect(await spy.writes.isEmpty)
	}

	@Test func taskChecksTerminalResultWithoutRepeatingStart() async throws {
		let spy = OperationsSpy(reply: #"{"id":3,"name":"CheckHealth","status":"queued"}"#, code: 201)
		let session = try await configured(spy)
		defer { withExtendedLifetime(session) {} }
		let model = ServerOperations.Model.shared(session)
		await model.load()
		let review = try #require(model.review(.maintenance(2, .health)))
		await model.submit(review)
		await model.submit(review)
		await model.check()
		#expect(model.outcome == .failed)
		#expect(await spy.writes == ["CheckHealth"])
	}

	@Test func rejectedStartIsNotQueued() async throws {
		let spy = OperationsSpy(code: 400)
		let session = try await configured(spy)
		defer { withExtendedLifetime(session) {} }
		let model = ServerOperations.Model.shared(session)
		await model.load()
		let review = try #require(model.review(.maintenance(2, .health)))
		await model.submit(review)
		#expect(model.outcome == .rejected)
		#expect(await spy.writes == ["CheckHealth"])
	}

	@Test func updateCommandCompletionIsNotProofOfInstallation() async throws {
		let spy = OperationsSpy(reply: #"{"id":9,"name":"ApplicationUpdate","status":"completed"}"#, code: 201)
		let session = try await configured(spy)
		defer { withExtendedLifetime(session) {} }
		let model = ServerOperations.Model.shared(session)
		await model.load()
		let review = try #require(model.review(.install("7.1.3.11104")))
		await model.submit(review)
		await model.check()
		#expect(model.outcome == .installing)
		#expect(!model.canSubmit)
		#expect(await spy.writes == ["ApplicationUpdate"])
	}

	@Test func clearEventsNeedsFreshReviewAndNeverDeletesFiles() async throws {
		let spy = OperationsSpy(reply: #"{"id":10,"name":"ClearLog","status":"completed"}"#, code: 201)
		let session = try await configured(spy)
		defer { withExtendedLifetime(session) {} }
		let model = ServerOperations.Model.shared(session)
		await model.load()
		let stale = try #require(model.review(.clearEvents))
		await model.load()
		await model.submit(stale)
		#expect(await spy.writes.isEmpty)
		let fresh = try #require(model.review(.clearEvents))
		await model.submit(fresh)
		#expect(model.outcome == .completed)
		#expect(await spy.writes == ["ClearLog"])
	}

	@Test func competingRestoreBlocksReviewedRestart() async throws {
		let spy = OperationsSpy()
		let session = try await configured(spy)
		let model = ServerOperations.Model.shared(session)
		await model.load()
		let review = try #require(model.review(.restart))
		let reservation = UUID()
		session.adminWrite = reservation
		await model.submit(review)
		#expect(session.adminWrite == reservation)
		#expect(await spy.writes.isEmpty)
	}

	@Test func restartRequiresANewStartTime() async throws {
		let spy = OperationsSpy(reply: #"{"restarting":true}"#)
		let session = try await configured(spy)
		defer { withExtendedLifetime(session) {} }
		let model = ServerOperations.Model.shared(session)
		await model.load()
		let review = try #require(model.review(.restart))
		await model.submit(review)
		#expect(session.adminWrite == review.id)
		await model.check()
		#expect(session.adminWrite == nil)
		#expect(model.outcome == .restarted)
		#expect(await spy.writes == ["system/restart"])
	}

	@Test func expectedShutdownDoesNotClaimProofOfExit() async throws {
		let spy = OperationsSpy(reply: #"{"shuttingDown":true}"#, offline: true)
		let session = try await configured(spy)
		defer { withExtendedLifetime(session) {} }
		let model = ServerOperations.Model.shared(session)
		await model.load()
		let review = try #require(model.review(.shutdown))
		await model.submit(review)
		await model.check()
		#expect(model.outcome == .expectedOffline)
		#expect(await spy.writes == ["system/shutdown"])
	}

	@Test func lostReplyHasBoundedChecksAndNoReplayAcrossReopening() async throws {
		let spy = OperationsSpy(code: 0, offline: true)
		let session = try await configured(spy)
		defer { withExtendedLifetime(session) {} }
		let model = ServerOperations.Model.shared(session)
		await model.load()
		let review = try #require(model.review(.restart))
		await model.submit(review)
		await model.observe(sleep: {})
		let reopened = ServerOperations.Model.shared(session)
		await reopened.submit(review)
		#expect(reopened.outcome == .unverified)
		#expect(!reopened.canSubmit)
		#expect(await spy.checks == ServerOperations.Model.checkLimit)
		#expect(await spy.writes == ["system/restart"])
	}
}
