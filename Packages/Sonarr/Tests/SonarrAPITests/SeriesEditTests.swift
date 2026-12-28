import Foundation
import SonarrAPI
import Testing

@Test(arguments: ["tags", "path", "move"])
func seriesMutationsKeepSeasons(mode: String) async throws {
	let json = """
		{"id":2,"title":"Sky","path":"/old","tags":[2],"monitored":true,"other":3,
		"seasons":[{"seasonNumber":1,"monitored":true}]}
		"""
	let item = try JSONDecoder().decode(Wire.self, from: Data(json.utf8))
	var edit = SeriesEdit(item)
	if mode == "tags" { edit.fields["tags"] = .list([.int(5)]) } else { edit.fields["path"] = .text("/new") }
	edit.move = mode == "move"
	let expected = edit.fields
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			if request.httpMethod == "PUT" {
				#expect((url.query ?? "") == (mode == "move" ? "moveFiles=true" : ""))
				let body = try #require(request.httpBody)
				#expect(try JSONDecoder().decode(Wire.self, from: body) == expected)
			}
			if url.path.hasSuffix("/command") { return (Data("[]".utf8), response) }
			return (Data(json.utf8), response)
		})
	let result = try await client.editSeries(edit)
	#expect(!result.verified && result.command == nil)
}
