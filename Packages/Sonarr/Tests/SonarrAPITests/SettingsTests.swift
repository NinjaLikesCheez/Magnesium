import Foundation
import SonarrAPI
import Testing

@Test func preserveWebFormatsAndLanguage() throws {
	let json = #"{"id":1,"uiLanguage":789,"timeFormat":"HH:mm","shortDateFormat":"future","theme":"dark","hidden":[1]}"#
	let start = try SettingsDraft(section: .ui, resource: Data(json.utf8))
	var edit = start
	edit.values["theme"] = "light"
	let data = try edit.merged(with: start)
	let result = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
	#expect(result["uiLanguage"] as? Int == 789)
	#expect(result["shortDateFormat"] as? String == "future")
	#expect(result["timeFormat"] as? String == "HH:mm")
	#expect(result["theme"] as? String == "light")
	#expect(result["hidden"] as? [Int] == [1])
	let changed = try SettingsDraft(section: .ui, resource: data)
	#expect(throws: ConfigError.self) { try edit.merged(with: changed) }
}
@Test func namingPreviewUsesDraftAndNullMeansInvalid() async throws {
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			#expect(request.httpMethod == "GET")
			#expect(url.path == "/api/v3/config/naming/examples")
			#expect(url.query?.contains("id=1") == true)
			#expect(url.query?.contains("standardEpisodeFormat=updated") == true)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(#"{"singleEpisodeExample":null,"dailyEpisodeExample":"A"}"#.utf8), response)
		})
	var draft = try SettingsDraft(section: .naming, resource: Data(#"{"id":1,"standardEpisodeFormat":"old"}"#.utf8))
	draft.values["standardEpisodeFormat"] = "updated"
	let examples = try await client.namingExamples(draft)
	#expect(examples == ["dailyEpisodeExample": "A"])
}
@Test func mediaPolicyPreservesDisabledFields() throws {
	let json = """
		{"id":1,"importExtraFiles":false,"extraFileExtensions":"srt","minimumFreeSpaceWhenImporting":200,
		"chmodFolder":"755","skipFreeSpaceCheckWhenImporting":false}
		"""
	let start = try SettingsDraft(section: .media, resource: Data(json.utf8))
	var draft = start
	draft.values["skipFreeSpaceCheckWhenImporting"] = "true"
	let body = try draft.merged(with: start)
	let result = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
	#expect(result["extraFileExtensions"] as? String == "srt")
	#expect(result["chmodFolder"] as? String == "755")
	#expect(result["skipFreeSpaceCheckWhenImporting"] as? Bool == true)
	draft.values["minimumFreeSpaceWhenImporting"] = "1"
	#expect(throws: Failure.invalidResponse) { try draft.merged(with: start) }
}
