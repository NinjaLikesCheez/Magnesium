import Foundation
import SonarrAPI
import Testing

@Test func importsKeepServerPath() async throws {
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(#"[{"tvdbId":2,"title":"Sky","folder":"New"}]"#.utf8), response)
		})
	let folder = try JSONDecoder().decode(RemotePath.self, from: Data(#"{"path":"/tv/old"}"#.utf8))
	var row = FolderMatch(folder: folder, root: "/tv")
	var defaults = AddPreferences(); defaults.profileID = 2
	row.choice = try await client.lookup("Sky").first
	let result = try row.resource(defaults, type: "standard")
	#expect(result["path"] == .text("/tv/old"))
	#expect(result["addOptions"]["searchForMissingEpisodes"] == .flag(false))
}
