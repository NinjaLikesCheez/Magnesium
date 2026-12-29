import Foundation
import SonarrAPI
import Testing

@Test func serverPathsAreNotLocalPaths() async throws {
	let share = #"\\nas\TV+HD\Shows"#
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			if request.httpMethod == "DELETE" {
				#expect(url.path == "/api/v3/rootfolder/7")
				#expect(request.httpBody == nil)
			} else {
				#expect(url.absoluteString.contains("%2B"))
				#expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == share)
			}
			return (
				Data(#"{"directories":[]}"#.utf8),
				try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			)
		})
	_ = try await client.folders(share)
	try await client.unregisterRoot(7)
}

@Test func rootMatchesOnlyItsOwnDirectory() throws {
	let root = try JSONDecoder().decode(RootFolder.self, from: Data(#"{"id":7,"path":"C:\\TV"}"#.utf8))
	let raw = """
		[{"id":1,"title":"Sky","path":"c:\\\\TV\\\\Sky","monitored":true},
		{"id":2,"title":"Sea","path":"C:\\\\TV2\\\\Sea","monitored":true}]
		"""
	let shows = try JSONDecoder().decode([Series].self, from: Data(raw.utf8))
	#expect(shows.filter(root.contains).map(\.id) == [1])
}
