import Foundation
import Testing

@testable import RadarrAPI

@Suite struct MovieFileWriteTests {
	@Test func deletionUsesOnlySelectedFileIDs() async throws {
		let spy = Spy(Data("{}".utf8))
		let api = try client(spy)
		try await api.deleteFiles([row(33), row(31)])
		let requests = await spy.requests
		#expect(requests.map(\.httpMethod) == ["DELETE"])
		let request = try #require(requests.first)
		#expect(request.url?.path.hasSuffix("/moviefile/bulk") == true)
		let data = try #require(request.httpBody)
		#expect(try JSONDecoder().decode([String: [Int]].self, from: data) == ["movieFileIds": [31, 33]])
	}

	@Test func singleFileIsNotMovieRemoval() async throws {
		let spy = Spy(Data())
		let api = try client(spy)
		await #expect(throws: RadarrError.validation) { try await api.deleteFiles([]) }
		await #expect(throws: RadarrError.validation) { try await api.deleteFiles([row(0), row(31)]) }
		await #expect(throws: RadarrError.validation) { try await api.deleteFiles([row(31), row(32, movie: 8)]) }
		try await api.deleteFiles([row(31)])
		let requests = await spy.requests
		#expect(requests.map(\.httpMethod) == ["DELETE"])
		#expect(requests.first?.url?.path.hasSuffix("/moviefile/31") == true)
		#expect(requests.first?.httpBody == nil)
	}

	private func row(_ id: Int, movie: Int = 7) throws -> MovieFile {
		try JSONDecoder().decode(MovieFile.self, from: Data("{\"id\":\(id),\"movieId\":\(movie)}".utf8))
	}

	private let file = #"""
		{"id":31,"movieId":7,"indexerFlags":8,"relativePath":"A.mkv","size":22,"edition":"Old","mediaInfo":{"future":42},
		"quality":{"quality":{"id":4,"name":"HD"},"revision":{"version":2}},"languages":[{"id":1,"name":"English"}]}
		"""#

	@Test func correctionPreservesRevisionAndLeavesMediaInfoToRadarr() async throws {
		let original = try JSONDecoder().decode(MovieFile.self, from: Data(file.utf8))
		let spy = Spy { [file] request in
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 202, httpVersion: nil, headerFields: nil))
			return (Data(file.utf8), response)
		}
		var draft = FileCorrection(original)
		draft.edition = "Extended"
		draft.quality = 5
		draft.languages = [2]
		let options = FileOptions(
			qualities: [.init(id: 5, resolution: 1080, source: nil, modifier: nil, name: "Full HD")],
			languages: [.init(id: 2, name: "French")])
		try await client(spy).correctFile(draft, options: options)
		let requests = await spy.requests
		#expect(requests.map(\.httpMethod) == ["PUT"])
		let request = try #require(requests.first)
		#expect(request.url?.path.hasSuffix("/moviefile/31") == true)
		let data = try #require(request.httpBody)
		let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
		#expect(Set(body.keys) == ["id", "movieId", "quality", "languages", "edition", "indexerFlags"])
		#expect(body["indexerFlags"] as? Int == 8)
		#expect(body["edition"] as? String == "Extended")
		let updated = try JSONDecoder().decode(MovieFile.self, from: data)
		#expect(updated.quality?.revision?.version == 2)
		#expect(updated.quality?.quality?.id == 5)
		#expect(updated.languages?.compactMap(\.id) == [2])
	}
}
