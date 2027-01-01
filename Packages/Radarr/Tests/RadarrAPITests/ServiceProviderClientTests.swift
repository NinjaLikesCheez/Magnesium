import Foundation
import Testing

@testable import RadarrAPI

struct ServiceProviderClientTests {
	private struct Reply: RadarrTransport {
		let path: String
		let method: String
		let code: Int
		let body: String
		var expected: FilterValue?

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			let url = try #require(request.url)
			#expect(url.host == "radarr.invalid")
			#expect(url.path == "/movies/api/v3/" + path)
			#expect(url.query == nil)
			#expect(request.httpMethod == method)
			if let expected {
				let data = try #require(request.httpBody)
				#expect(try JSONDecoder().decode(FilterValue.self, from: data) == expected)
			} else {
				#expect(request.httpBody == nil)
			}
			let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
			return (Data(body.utf8), response)
		}

		func client() throws -> RadarrClient {
			let url = try #require(URL(string: "https://radarr.invalid/movies"))
			return try RadarrClient(baseURL: url, apiKey: { UUID().uuidString }, transport: self)
		}
	}

	@Test func maskedClientCreationAndRemovalUseRadarrOnly() async throws {
		let item = #"""
			{"name":"Client","implementation":"Example","configContract":"ExampleSettings","priority":2,"enable":true,
			"fields":[{"name":"password","type":"password","value":"********"}]}
			"""#
		var row = try JSONDecoder().decode(ProviderResource.self, from: Data(item.utf8))
		row["id"] = .integer(8)
		let data = try JSONEncoder().encode(row)
		let update = Reply(path: "downloadclient/8", method: "PUT", code: 202,
			body: try #require(String(data: data, encoding: .utf8)),
			expected: try JSONDecoder().decode(FilterValue.self, from: data))
		let saved = try await update.client().saveProvider(row, kind: .downloadclient)
		#expect(saved == 8)
		row["id"] = .integer(0)
		row.set("password", .text(""))
		let create = Reply(path: "downloadclient", method: "POST", code: 201, body: update.body,
			expected: try JSONDecoder().decode(FilterValue.self, from: JSONEncoder().encode(row)))
		let created = try await create.client().saveProvider(row, kind: .downloadclient)
		#expect(created == 8)
		let remove = Reply(path: "downloadclient/8", method: "DELETE", code: 200, body: "{}")
		try await remove.client().removeProvider(8, kind: .downloadclient)
	}

	@Test func commandReadbackCannotAdoptAnotherJob() async throws {
		let start = Reply(path: "command", method: "POST", code: 201,
			body: #"{"id":11,"status":"queued","name":"RssSync"}"#, expected: .object(["name": .text("RssSync")]))
		let command = try await start.client().syncProviderRSS()
		#expect(command.active)
		let wrong = Reply(path: "command/11", method: "GET", code: 200,
			body: #"{"id":12,"status":"completed","name":"RssSync"}"#)
		await #expect(throws: RadarrError.invalidResponse) {
			_ = try await wrong.client().providerSyncStatus(command.id)
		}
	}

	@Test func partialBulkResponseIsUncertain() async throws {
		let providers = try JSONDecoder().decode([ProviderResource].self, from: Data(rows.utf8))
		let bulk = ServiceProviderBulk(ids: [1, 2], changes: ["priority": .integer(2)])
		let reply = Reply(path: "indexer/bulk", method: "PUT", code: 200, body: rows, expected: .object(bulk.payload))
		await #expect(throws: RadarrWriteError.uncertain) {
			try await reply.client().updateProviders(bulk, kind: .indexer, rows: providers)
		}
	}

	@Test func categorySelectionsMustBeTypedAndUnique() throws {
		let template = #"""
			{"implementation":"Torznab","configContract":"TorznabSettings","fields":[{"name":"categories",
			"type":"select","selectOptionsProviderAction":"newznabCategories","value":[2000,2000]}]}
			"""#
		var item = try JSONDecoder().decode(ProviderResource.self, from: Data(template.utf8))
		#expect(item.supportsCategories && !item.validCategories)
		item.set("categories", .list([.text("2000")]))
		#expect(!item.validCategories)
		item.set("categories", .list([.integer(2000)]))
		#expect(item.validCategories)
	}

	private let rows = #"""
		[{"id":1,"implementation":"Newznab","configContract":"NewznabSettings","priority":2,"fields":[],
		"supportsRss":true,"supportsSearch":true,"enableRss":false},
		{"id":2,"implementation":"Torznab","configContract":"TorznabSettings","priority":3,"fields":[],
		"supportsRss":false,"supportsSearch":true,"enableRss":false}]
		"""#

	@Test func bulkHonorsSharedCapabilitiesAndDetectsPartialReadback() throws {
		let providers = try JSONDecoder().decode([ProviderResource].self, from: Data(rows.utf8))
		let rss = ServiceProviderBulk(ids: [1, 2], changes: ["enableRss": .flag(true)])
		#expect(!rss.valid(for: .indexer, rows: providers))
		let bulk = ServiceProviderBulk(ids: [1, 2], changes: ["priority": .integer(2)])
		#expect(bulk.valid(for: .indexer, rows: providers))
		#expect(bulk.matchingIDs(in: providers) == [1])
		#expect(bulk.payload["enableRss"] == nil)
		#expect(bulk.payload["ids"] == .list([.integer(1), .integer(2)]))
	}

	@Test func globalRetryRetainsUnknownSettings() async throws {
		let body = #"""
			{"id":1,"autoRedownloadFailed":true,"autoRedownloadFailedFromInteractiveSearch":false,
			"enableCompletedDownloadHandling":true,"futurePolicy":{"enabled":true}}
			"""#
		let values = try JSONDecoder().decode([String: FilterValue].self, from: Data(body.utf8))
		let config = ServiceProviderConfig(values: values)
		let reply = Reply(path: "config/downloadclient/1", method: "PUT", code: 202,
			body: body, expected: .object(config.values))
		try await reply.client().saveProviderConfig(config, kind: .downloadclient)
	}

	@Test func intervalAndRetryPoliciesStaySeparate() {
		var config = ServiceProviderConfig(values: ["id": .integer(1), "rssSyncInterval": .integer(15)])
		#expect(config.valid(for: .indexer))
		#expect(!config.valid(for: .downloadclient))
		config.values["rssSyncInterval"] = .integer(9)
		#expect(!config.valid(for: .indexer))
		config.values["rssSyncInterval"] = .integer(0)
		#expect(config.valid(for: .indexer))
	}
}
