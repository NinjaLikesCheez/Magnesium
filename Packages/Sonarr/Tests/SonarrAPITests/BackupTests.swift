import SonarrAPI
import Testing

@Test func onlyRelativeBackupPaths() throws {
	let name = "sonarr.zip"
	var row = Wire.map(["name": .text(name), "path": .text("/backup/manual/sonarr.zip")])
	#expect(try Client.backupPath(row) == "backup/manual/sonarr.zip")
	for path in ["https://example.invalid/sonarr.zip", "/backup/../sonarr.zip", "/backup/manual/other.zip"] {
		row["path"] = .text(path)
		#expect(throws: Failure.self) { try Client.backupPath(row) }
	}
}
