import Foundation
import SonarrAPI
import Testing

@Test func portChangesKeepUnrelatedSettings() throws {
	let data = Data(#"{"id":1,"port":80,"apiKey":"fixture","backupInterval":7}"#.utf8)
	let snapshot = try SettingsDraft(section: .host, resource: data)
	var draft = snapshot
	#expect(draft.values["apiKey"] == nil)
	draft.values["port"] = "443"
	let merged = try JSONDecoder().decode(Wire.self, from: draft.merged(with: snapshot))
	#expect(merged["apiKey"] == .text("fixture"))
	#expect(merged["backupInterval"] == .int(7))
}
