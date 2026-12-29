import Foundation
import SonarrAPI
import Testing

@Test func archiveBounds() throws {
	for ext in ["db", "zip", "xml"] {
		let file = URL(fileURLWithPath: "backup." + ext)
		try Client.validateArchive(file, size: 500_000_000)
		#expect(throws: Failure.self) { try Client.validateArchive(file, size: 500_000_001) }
	}
	#expect(throws: Failure.self) { try Client.validateArchive(URL(fileURLWithPath: "backup.txt"), size: 10) }
}
