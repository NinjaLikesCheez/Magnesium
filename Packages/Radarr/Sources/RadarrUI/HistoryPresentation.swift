import Foundation
import RadarrAPI

extension HistoryEvent {
	var matchedMovie: MovieSummary? {
		guard let movie, movie.id == movieId, movie.id > 0, Int32(exactly: movie.id) != nil else { return nil }
		return movie
	}

	var source: String? {
		guard let sourceTitle else { return nil }
		// Deletions and renames can carry the full path in sourceTitle.
		return sourceTitle.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
	}

	var heading: String { matchedMovie?.displayTitle ?? source ?? "Movie unavailable" }

	var timestamp: String {
		guard let date, let value = try? Date.ISO8601FormatStyle(includingFractionalSeconds: date.contains(".")).parse(date)
		else { return "Unknown date" }
		return value.formatted(date: .abbreviated, time: .shortened)
	}

	var label: String {
		switch eventType {
		case "grabbed": "Grabbed"
		case "downloadFailed": "Download failed"
		case "downloadFolderImported": "Download imported"
		case "movieFolderImported": "Movie folder imported"
		case "movieFileDeleted": data?.reason?.lowercased() == "upgrade" ? "File deleted for upgrade" : "File deleted"
		case "movieFileRenamed": "File renamed"
		case "downloadIgnored": "Download ignored"
		default: "Other activity"
		}
	}

	func matchesGrab(_ other: Self) -> Bool {
		id == other.id && eventType == "grabbed" && eventType == other.eventType && matchedMovie != nil
			&& sameDownload(as: other) && date == other.date && sourceTitle == other.sourceTitle
	}

	func sameDownload(as other: Self) -> Bool {
		guard let movieId, movieId > 0, movieId == other.movieId, let downloadId,
			!downloadId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
		return downloadId == other.downloadId
	}
}
