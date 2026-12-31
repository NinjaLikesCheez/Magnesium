import Foundation
import Testing

@testable import RadarrAPI

@Suite struct LibraryImportClientTests {
	private func row(_ id: Int, _ path: String) -> LibraryImportItem {
		LibraryImportItem(tmdbId: id, path: path, qualityProfileId: 7, minimumAvailability: .inCinemas, monitored: false)
	}

	@Test func exactFolderAndPolicyOnly() async throws {
		let spy = Spy(Data(#"[{"id":9,"tmdbId":42,"path":"/A + B"}]"#.utf8))
		let result = try await client(spy).importLibrary([row(41, "/C"), row(42, "/A + B")])
		#expect(result == [42])
		let request = try #require(await spy.requests.first)
		#expect(request.httpMethod == "POST")
		#expect(request.url?.path.hasSuffix("/radarr/api/v3/movie/import") == true)
		#expect(request.url?.query == nil)
		let data = try #require(request.httpBody)
		let rows = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
		#expect(rows.count == 2)
		let last = try #require(rows.last)
		#expect(Set(last.keys) == ["path", "tmdbId", "qualityProfileId", "minimumAvailability", "monitored"])
		#expect(last["path"] as? String == "/A + B")
		#expect(last["tmdbId"] as? Int == 42)
		#expect(last["qualityProfileId"] as? Int == 7)
		#expect(last["minimumAvailability"] as? String == "inCinemas")
		#expect(last["monitored"] as? Bool == false)
	}

	@Test func rejectsDuplicatesAndEmptyPathsLocally() async throws {
		let spy = Spy(Data())
		let api = try client(spy)
		for batch in [[], [row(1, " ")], [row(1, "/A"), row(1, "/B")], [row(1, "/A"), row(2, "/A")]] {
			await #expect(throws: RadarrError.validation) { try await api.importLibrary(batch) }
		}
		#expect(await spy.requests.isEmpty)
	}

	@Test func wrongPathIsNotSuccess() async throws {
		let spy = Spy(Data(#"[{"id":9,"tmdbId":42,"path":"/B"}]"#.utf8))
		await #expect(throws: RadarrWriteError.uncertain) { try await client(spy).importLibrary([row(42, "/A")]) }
		#expect(await spy.requests.count == 1)
	}
}
