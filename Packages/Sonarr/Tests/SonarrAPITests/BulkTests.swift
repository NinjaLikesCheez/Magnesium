import Foundation
import SonarrAPI
import Testing

@Test func bulkRespectsCapabilitiesAndOnlySendsChangedFields() throws {
	let item = Provider(.map(["id": .int(7), "supportsRss": .flag(true), "supportsSearch": .flag(false)]))
	let type = ProviderType.indexer
	let bytes = try type.bulkPayload([item], changes: ["enableRss": .flag(true)], delete: false)
	let fields = try JSONDecoder().decode(Wire.self, from: bytes)
	#expect(fields == .map(["ids": .list([.int(7)]), "enableRss": .flag(true)]))
	#expect(throws: Failure.invalidResponse) {
		try type.bulkPayload([item], changes: ["enableAutomaticSearch": .flag(true)], delete: false)
	}
}
@Test func clientBulkDoesNotEnableRemovalByDefault() throws {
	let client = Provider(.map(["id": .int(4), "enable": .flag(true), "removeFailedDownloads": .flag(true)]))
	let type = ProviderType.downloadclient
	let data = try type.bulkPayload([client], changes: ["enable": .flag(false)], delete: false)
	let body = try JSONDecoder().decode(Wire.self, from: data)
	#expect(body["removeFailedDownloads"] == .null)
	#expect(body["enable"] == .flag(false))
	#expect(throws: Failure.invalidResponse) {
		try type.bulkPayload([client], changes: ["priority": .int(99)], delete: false)
	}
	let deletion = try type.bulkPayload([client], changes: [:], delete: true)
	#expect(try JSONDecoder().decode(Wire.self, from: deletion) == .map(["ids": .list([.int(4)])]))
}
@Test func sameTitleDifferentExclusionIDs() async throws {
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			#expect(url.path == "/api/v3/importlistexclusion/bulk")
			#expect(request.httpMethod == "DELETE")
			let body = try #require(request.httpBody)
			#expect(try JSONDecoder().decode([String: [Int]].self, from: body) == ["ids": [2, 9]])
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data("{}".utf8), response)
		})
	let shows = [Exclusion(id: 2, tvdbId: 99, title: "Twin"), Exclusion(id: 9, tvdbId: 1, title: "Twin")]
	try await client.deleteExclusions(Set(shows.compactMap(\.id)))
}
