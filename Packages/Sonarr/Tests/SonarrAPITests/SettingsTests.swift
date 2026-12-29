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
