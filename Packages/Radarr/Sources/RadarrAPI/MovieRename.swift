import Foundation

package struct MovieRename: Sendable {
	package enum Location: Equatable, Sendable { case original, proposed, unknown }

	/// Compare remote paths byte for byte, including Unicode normalization differences.
	package struct Review: Sendable, Hashable {
		let movieID, fileID, tmdbID: Int
		fileprivate let size: Int64
		fileprivate let folder, source, target, example: Data
		package var current: String { String(data: source, encoding: .utf8) ?? "" }
		package var proposed: String { String(data: target, encoding: .utf8) ?? "" }
	}

	package let folder: String
	package let folderExample: String
	package let current, proposed: String?
	package let unchanged: Bool
	package fileprivate(set) var review: Review?
}

private struct RenameRow: Decodable {
	let movieId, movieFileId: Int
	let existingPath, newPath: String
}

extension RadarrClient {
	package func renamePreview(_ id: Int) async throws -> MovieRename {
		struct Example: Decodable { let folder: String }
		let movie = try await movie(id)
		guard let folder = movie.metadata.path, folder.validServerFolder, !folder.serverKey.isEmpty,
			!(folder.contains("/") && folder.contains("\\")) else { throw RadarrError.validation }
		let example: Example = try await get("movie/\(id)/folder")
		let files = try await movieFiles(id)
		let rows: [RenameRow] = try await get("rename", query: movieQuery(id))
		guard rows.allSatisfy({ $0.movieId == id }) else { throw RadarrError.invalidResponse }
		let separator = folder.contains("\\") ? "\\" : "/"
		let prefix = folder.hasSuffix(separator) ? folder : folder + separator
		let row = rows.first
		let current = files.first?.relativePath.map { prefix + $0 }
		let proposed = row.map { prefix + $0.newPath }
		var preview = MovieRename(
			folder: folder, folderExample: example.folder, current: current, proposed: proposed,
			unchanged: rows.isEmpty || (rows.count == 1 && row?.existingPath == row?.newPath))
		// RenameFiles takes IDs, not destinations. Only offer a single direct child whose
		// source and destination can both be checked in one nonempty directory listing.
		guard !preview.unchanged, rows.count == 1, let row, files.count == 1, let file = files.first,
			let current, let proposed, movie.summary.hasFile != false, let tmdb = movie.summary.tmdbId, validID(tmdb),
			validID(row.movieFileId), movie.summary.movieFileId == row.movieFileId, file.id == row.movieFileId,
			file.relativePath?.utf8.elementsEqual(row.existingPath.utf8) == true,
			file.path?.utf8.elementsEqual(current.utf8) == true, let size = file.size, size > 0,
			[row.existingPath, row.newPath].allSatisfy(Self.safeFilename),
			current.serverKey != proposed.serverKey else { return preview }
		let review = MovieRename.Review(
			movieID: id, fileID: row.movieFileId, tmdbID: tmdb, size: size, folder: Data(folder.utf8),
			source: Data(current.utf8), target: Data(proposed.utf8), example: Data(example.folder.utf8))
		if try await contents(folder).location(review) == .original { preview.review = review }
		return preview
	}

	private static func safeFilename(_ name: String) -> Bool {
		!name.isEmpty && !name.hasSuffix(".") && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
			&& name.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)) == nil
	}

	/// RenameMovieFileService catches per-file errors, including collisions, even on a completed job.
	package func renameLocation(_ review: MovieRename.Review) async throws -> MovieRename.Location {
		let movie = try await movie(review.movieID)
		let files = try await movieFiles(review.movieID)
		guard let folder = movie.metadata.path, Data(folder.utf8) == review.folder,
			movie.summary.tmdbId == review.tmdbID, movie.summary.movieFileId == review.fileID,
			files.count == 1, let file = files.first, file.id == review.fileID, file.size == review.size,
			let path = file.path else { return .unknown }
		let location = try await contents(folder).location(review)
		let expected = location == .original ? review.source : review.target
		return Data(path.utf8) == expected ? location : .unknown
	}
}

extension Contents {
	fileprivate func location(_ review: MovieRename.Review) -> MovieRename.Location {
		let keys = [review.current.serverKey, review.proposed.serverKey]
		let matches = files.filter { keys.contains($0.path.serverKey) }
		guard matches.count == 1, let file = matches.first, file.size == review.size,
			!directories.contains(where: { keys.contains($0.path.serverKey) }) else { return .unknown }
		if Data(file.path.utf8) == review.source { return .original }
		if Data(file.path.utf8) == review.target { return .proposed }
		return .unknown
	}
}
