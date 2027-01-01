import Foundation
import Testing

@testable import TautulliAPI
@testable import TautulliUI

@Suite @MainActor struct AdministrationModelTests {
	private actor Fixture {
		let scenario: String
		var writes: [String] = []
		var reads = 0
		init(_ scenario: String) { self.scenario = scenario }

		func send(_ request: URLRequest) throws -> (Data, URLResponse) {
			let url = try #require(request.url)
			var status = 200
			var data = "{}"
			switch url.query {
			case "cmd=docs":
				data = """
					{"get_tautulli_info":"Info","backup_config":"Config","get_users":"Users",
					"edit_user":"Edit","get_libraries_table":"List"}
					"""
			case "cmd=get_tautulli_info":
				let version = scenario == "legacy" || (scenario == "downgrade" && reads > 1) ? "v2.17.2" : "v2.19.0"
				data = #"{"tautulli_version":"\#(version)"}"#
			case "cmd=get_users":
				reads += 1
				let changed = scenario == "concurrent" ? reads > 1 : !writes.isEmpty && scenario == "saved"
				data = """
					[{"user_id":7,"row_id":6,"friendly_name":"Lake","is_active":1,"is_archived":0,
					"keep_history":\(changed ? 0 : 1)}]
					"""
				if scenario == "missing" && reads > 1 { data = "[]" }
			case nil:
				#expect(request.httpMethod == "POST")
				let body = try #require(request.httpBody)
				writes.append(try #require(String(data: body, encoding: .utf8)))
				if scenario == "lost" { throw URLError(.timedOut) }
				if scenario == "disk" { status = 400 }
				if scenario == "denied" { status = 403 }
				if scenario == "saved" || scenario == "conflict" { data = #""Successfully updated user.""# }
			default:
				status = 403
			}
			let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
			return (Data(#"{"response":{"result":"success","data":\#(data)}}"#.utf8), response)
		}
	}

	private func makeModel(_ fixture: Fixture, operations: ServerOperations = ServerOperations()) throws
		-> AdministrationView.Model {
		let connection = try Connection(address: "https://example.invalid", apiKey: "fixture")
		let client = TautulliClient(connection: connection) { try await fixture.send($0) }
		return AdministrationView.Model(client: client, operations: operations) { true }
	}

	@Test(arguments: ["saved", "concurrent", "missing", "conflict", "cancel", "denied"])
	func reviewedHistory(_ scenario: String) async throws {
		let fixture = Fixture(scenario)
		let model = try makeModel(fixture)
		model.setEnabled(true)
		await model.load()
		#expect(model.unavailable.contains(.libraries))
		let row = try #require(model.rows[.viewers]?.first)
		model.preview(.history(row))
		let review = try #require(model.review)
		if scenario == "cancel" { model.setEnabled(false) }
		await model.confirm(review)
		let writes = await fixture.writes
		let reads = await fixture.reads
		switch scenario {
		case "cancel": #expect(writes.isEmpty)
		case "concurrent", "missing":
			#expect(writes.isEmpty)
			#expect(model.result == .stale)
		default:
			#expect(writes.count == 1)
			#expect(reads == 3)
			let expected: AdministrationView.Model.Result =
				scenario == "saved" ? .verified : (scenario == "denied" ? .rejected : .conflict)
			#expect(model.result == expected)
		}
	}

	@Test(arguments: ["legacy", "downgrade"])
	func serversResettingOmittedOptionsAreBlocked(_ scenario: String) async throws {
		let fixture = Fixture(scenario)
		let model = try makeModel(fixture)
		model.setEnabled(true)
		await model.load()
		let row = try #require(model.rows[.viewers]?.first)
		model.preview(.history(row))
		if scenario == "legacy" {
			#expect(model.review == nil)
		} else {
			let approval = try #require(model.review)
			await model.confirm(approval)
			#expect(model.result == .stale)
		}
		let writes = await fixture.writes
		#expect(writes.isEmpty)
	}

	@Test(arguments: ["accepted", "lost"])
	func acknowledgementOnlyReleasesTheCheckedBackup(_ scenario: String) async throws {
		let fixture = Fixture(scenario)
		let operations = ServerOperations()
		let model = try makeModel(fixture, operations: operations)
		model.setEnabled(true)
		await model.load()
		model.preview(.configuration)
		await model.confirm(try #require(model.review))
		let first = try #require(model.acknowledgement(for: .configuration))
		model.setEnabled(false)
		model.acknowledge(.configuration, attempt: first)
		let reopened = try makeModel(fixture, operations: operations)
		reopened.setEnabled(true)
		await reopened.load()
		#expect(!reopened.canReview(.configuration))
		reopened.acknowledge(.configuration, attempt: first)
		#expect(reopened.canReview(.configuration))
		#expect(await fixture.writes.count == 1)
		reopened.preview(.configuration)
		await reopened.confirm(try #require(reopened.review))
		reopened.acknowledge(.configuration, attempt: first)
		#expect(!reopened.canReview(.configuration))
		#expect(await fixture.writes.count == 2)
	}

	@Test(arguments: ["accepted", "disk", "lost"])
	func backupIsNeverReplayed(_ scenario: String) async throws {
		let fixture = Fixture(scenario)
		let operations = ServerOperations()
		let model = try makeModel(fixture, operations: operations)
		model.preview(.configuration)
		#expect(model.review == nil)
		model.setEnabled(true)
		await model.load()
		model.preview(.database)
		#expect(model.review == nil)
		model.preview(.configuration)
		let review = try #require(model.review)
		await model.confirm(review)
		await model.confirm(review)
		let writes = await fixture.writes
		#expect(writes == ["cmd=backup_config"])
		let expected: AdministrationView.Model.Result =
			scenario == "accepted" ? .accepted : (scenario == "disk" ? .rejected : .unknown)
		#expect(model.result == expected)
		if scenario != "disk" { #expect(!model.canReview(.configuration)) }
		let reopened = try makeModel(fixture, operations: operations)
		reopened.setEnabled(true)
		await reopened.load()
		#expect(reopened.canReview(.configuration) == (scenario == "disk"))
	}
}
