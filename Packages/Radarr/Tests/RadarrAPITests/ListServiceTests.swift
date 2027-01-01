import Foundation
import Testing

@testable import RadarrAPI

struct ListServiceTests {
	@Test(arguments: [
		#"{"name":"headers","type":"keyValueList","value":[{"key":"Authorization","value":"fixture"}]}"#,
		#"{"name":"custom","type":"future","value":{"nested":"fixture"}}"#,
		#"{"name":"custom","type":"future","privacy":"password","value":"fixture"}"#,
		#"{"name":"apiKey","type":"password","value":"********"}"#,
	])
	func retainedSecretsBlockEndpointChanges(_ field: String) async throws {
		let json = #"""
			{"id":4,"name":"Example","implementation":"Example","configContract":"ExampleSettings",
			"fields":[{"name":"host","type":"textbox","value":"old.invalid"},\#(field)]}
			"""#
		let original = try JSONDecoder().decode(ProviderResource.self, from: Data(json.utf8))
		var draft = original
		draft["enable"] = .flag(true)
		#expect(original.allowsServiceDraft(draft))
		draft.set("host", .text("new.invalid"))
		#expect(!original.allowsServiceDraft(draft))
		let script = Script([])
		await #expect(throws: RadarrError.validation) {
			try await script.client().testService(.metadata, original: original, draft: draft, destination: nil)
		}
		await #expect(throws: RadarrError.validation) {
			try await script.client().saveService(.metadata, original: original, draft: draft, destination: nil)
		}
		#expect(await script.writes == 0)
	}

	private actor Script: RadarrTransport {
		var steps: [(String, Int, String)]
		var writes = 0
		init(_ steps: [(String, Int, String)]) { self.steps = steps }

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			let url = try #require(request.url)
			if request.httpMethod != "GET" { writes += 1 }
			let path = (request.httpMethod ?? "") + " " + url.path
			let index = try #require(steps.firstIndex { $0.0 == path })
			let step = steps.remove(at: index)
			#expect((request.httpMethod ?? "") + " " + url.path == step.0)
			if request.httpMethod == "PUT" {
				let body = try JSONDecoder().decode(FilterValue.self, from: #require(request.httpBody))
				#expect(body["future"] == .integer(9))
				#expect(body["enable"] == .flag(true))
			}
			let response = try #require(HTTPURLResponse(url: url, statusCode: step.1, httpVersion: nil, headerFields: nil))
			return (Data(step.2.utf8), response)
		}

		nonisolated func client() throws -> RadarrClient {
			let url = try #require(URL(string: "https://server.invalid"))
			return try RadarrClient(baseURL: url, apiKey: { "test" }, transport: self)
		}
	}

	private let consumer = #"""
		{"id":4,"name":"Example","implementation":"Example","configContract":"ExampleSettings",
		"enable":false,"fields":[{"name":"art","type":"future","value":{"custom":1}}],"future":9}
		"""#

	@Test func consumerPreservesUnknownSettingsWithoutRefreshCommand() async throws {
		let changed = consumer.replacingOccurrences(of: "false", with: "true")
		let script = Script([("GET /api/v3/metadata", 200, "[\(consumer)]"),
			("PUT /api/v3/metadata/4", 202, changed), ("GET /api/v3/metadata", 200, "[\(changed)]")])
		let original = try JSONDecoder().decode(ProviderResource.self, from: Data(consumer.utf8))
		var draft = original
		draft["enable"] = .flag(true)
		try await script.client().saveService(.metadata, original: original, draft: draft, destination: nil)
		#expect(await script.writes == 1)
		#expect(await script.steps.isEmpty)
	}

	@Test(arguments: [200, 204])
	func consumerTestAcknowledgement(_ status: Int) async throws {
		let script = Script([("GET /api/v3/metadata", 200, "[\(consumer)]"),
			("POST /api/v3/metadata/test", status, status == 204 ? "" : "{}")])
		let original = try JSONDecoder().decode(ProviderResource.self, from: Data(consumer.utf8))
		try await script.client().testService(.metadata, original: original, draft: original, destination: nil)
		#expect(await script.writes == 1)
	}

	@Test func failedConsumerTestNeverSaves() async throws {
		let script = Script([("GET /api/v3/metadata", 200, "[\(consumer)]"), ("POST /api/v3/metadata/test", 400, "[]")])
		let original = try JSONDecoder().decode(ProviderResource.self, from: Data(consumer.utf8))
		await #expect(throws: RadarrError.validation) {
			try await script.client().testService(.metadata, original: original, draft: original, destination: nil)
		}
		#expect(await script.writes == 1)
	}

	@Test func replacementRootAtSamePathRejectsReview() async throws {
		let row = #"""
			{"id":1,"name":"Example","implementation":"Example","configContract":"ExampleSettings","fields":[],
			"qualityProfileId":2,"tags":[],"monitor":"movieOnly","minimumAvailability":"released","rootFolderPath":"/synthetic"}
			"""#
		let script = Script([("GET /api/v3/importlist", 200, "[\(row)]"),
			("GET /api/v3/rootfolder", 200, #"[{"id":3,"path":"/synthetic","accessible":true}]"#),
			("GET /api/v3/qualityprofile", 200, #"[{"id":2,"name":"Example"}]"#), ("GET /api/v3/tag", 200, "[]")])
		let old = ListServiceDestination(id: 1, path: "/synthetic", profile: 2, tags: [])
		let item = try JSONDecoder().decode(ProviderResource.self, from: Data(row.utf8))
		await #expect(throws: RadarrError.validation) {
			try await script.client().saveService(.importlist, original: item, draft: item, destination: old)
		}
		#expect(await script.writes == 0)
		#expect(await script.steps.isEmpty)
	}

	@Test func missingSourceCapabilityDoesNotInventDefault() async throws {
		let script = Script([("GET /api/v3/config/metadata", 200, #"{"id":1}"#)])
		await #expect(throws: RadarrError.invalidResponse) {
			_ = try await script.client().serviceSettings(.metadata)
		}
		#expect(await script.writes == 0)
	}

	@Test func exclusionsReconcilePartialBulkByTMDB() async throws {
		let one = ListExclusion(id: nil, tmdbId: 7, movieTitle: "First", movieYear: 2001)
		let two = ListExclusion(id: nil, tmdbId: 8, movieTitle: "Second", movieYear: 2002)
		let first = #"[{"id":42,"tmdbId":7,"movieTitle":"First","movieYear":2001}]"#
		let script = Script([("GET /api/v3/exclusions", 200, "[]"), ("POST /api/v3/exclusions/bulk", 200, first),
			("GET /api/v3/exclusions", 200, first)])
		let result = try await script.client().exclusionChangeResult([one, two], removing: false)
		#expect(result.confirmed == [7])
		#expect(result.omitted == [8])
		#expect(await script.writes == 1)
	}

	@Test func excludedRecommendationIsNotPosted() async throws {
		let row = ListExclusion(id: nil, tmdbId: 7, movieTitle: "First", movieYear: 2001)
		let first = #"[{"id":42,"tmdbId":7,"movieTitle":"First","movieYear":2001}]"#
		let script = Script([("GET /api/v3/exclusions", 200, first)])
		await #expect(throws: RadarrError.validation) {
			_ = try await script.client().exclusionChangeResult([row], removing: false)
		}
		#expect(await script.writes == 0)
	}

	@Test func failedSyncIsNotCompletion() throws {
		let json = #"{"id":5,"name":"ImportListSync","status":"completed","result":"unsuccessful"}"#
		let job = try JSONDecoder().decode(ListServiceSync.self, from: Data(json.utf8))
		#expect(job.state == .failed)
	}
}
