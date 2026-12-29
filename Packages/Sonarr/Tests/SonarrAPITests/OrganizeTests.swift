import Foundation
import SonarrAPI
import Testing

@Test func seasonPackOnce() throws {
	let row = try JSONDecoder().decode(
		RenamePreview.self,
		from: Data(#"{"seriesId":2,"seasonNumber":1,"episodeFileId":3,"existingPath":"a","newPath":"b"}"#.utf8))
	#expect(try RenamePreview.unique([row, row]) == [row])
	#expect(SearchCommand.scan(2).name == "RescanSeries")
}
