import Foundation

private struct Contents: Decodable {
	struct Entry: Decodable {
		let path: String
		let size: Int64?
	}
	let directories, files: [Entry]

	// Radarr v7.1.2.11103 FileSystemLookupService removes SpecialFolders on every OS.
	private static let filtered: Set<String> = [
		"boot", "bootmgr", "cache", "msocache", "recovery", "$recycle.bin", "recycler", "system volume information",
		"temporary internet files", "windows", ".fseventd", ".spotlight", ".trashes", ".vol", "cachedmessages", "caches",
		"trash", ".@__thumb", "@eadir", "#recycle",
	]

	static func visibleParent(of path: String) -> String? {
		let separator: Character = path.contains("\\") ? "\\" : "/"
		guard path.validServerFolder, !(path.contains("/") && path.contains("\\")),
			let end = path.lastIndex(where: { $0 != separator }),
			let split = path[...end].lastIndex(of: separator),
			!filtered.contains(path[path.index(after: split)...end].lowercased())
		else { return nil }
		return String(path[...split])
	}
}

extension RadarrClient {
	// Use a trailing separator: otherwise lookup can fall back to listing the parent.
	private func contents(_ folder: String) async throws -> Contents {
		let separator = folder.contains("\\") ? "\\" : "/"
		let path = folder.hasSuffix(separator) ? folder : folder + separator
		return try await get("filesystem", query: [
			.init(name: "path", value: path), .init(name: "includeFiles", value: "true"),
		])
	}

	struct Location: Decodable {
		let id: Int
		let path: String
	}

	// Missing, unreadable and empty folders all return empty arrays, even with a parent.
	// Only a nonempty listing of direct siblings can establish absence before an overwrite.
	private func absent(_ path: String) async throws -> Bool {
		guard let parent = Contents.visibleParent(of: path) else { return false }
		let listing = try await contents(parent)
		let entries = listing.directories + listing.files
		return !entries.isEmpty && entries.allSatisfy {
			Contents.visibleParent(of: $0.path)?.utf8.elementsEqual(parent.utf8) == true && $0.path.serverKey != path.serverKey
		}
	}

	func validateDestination(_ review: MovieSettings.Review, fresh: MovieSettings) async throws {
		try await validateDestination(review, fresh: fresh, library: get("movie"))
	}

	func validateDestination(_ review: MovieSettings.Review, fresh: MovieSettings, library: [Location]) async throws {
		let conflict = MovieEditConflict(current: fresh.movie)
		guard fresh.roots.contains(where: { $0.id == review.draft.root && $0.accessible }),
			!fresh.path.serverKey.isEmpty, Set(library.map(\.id)).count == library.count,
			!review.path.overlapsFolder(fresh.path), !fresh.roots.contains(where: {
				$0.path.serverKey == review.path.serverKey || $0.path.serverKey.hasPrefix(review.path.serverKey + "/")
			}),
			library.filter({ $0.id == review.id }).map(\.path) == [fresh.path],
			library.allSatisfy({ location in
				location.id == review.id || (!location.path.isEmpty && !location.path.overlapsFolder(review.path)
					&& (!review.draft.move || !location.path.overlapsFolder(fresh.path)))
			}),
			try await absent(review.path)
		else { throw conflict }
		if review.draft.move {
			let files = try await movieFiles(review.id)
			guard Contents.visibleParent(of: fresh.path) != nil, !fresh.roots.contains(where: {
				$0.path.serverKey == fresh.path.serverKey || $0.path.serverKey.hasPrefix(fresh.path.serverKey + "/")
			}), let file = review.original.movie.metadata.movieFile,
				file.id == review.original.movie.summary.movieFileId, let id = file.id, validID(id),
				files.count == 1, files.first?.id == id, files.first?.relativePath == file.relativePath,
				files.first?.size == file.size, try await onDisk(file, in: fresh.path)
			else { throw conflict }
		}
	}

	private func onDisk(_ file: MovieFile, in folder: String) async throws -> Bool {
		guard let relative = file.relativePath, !relative.isEmpty, let size = file.size, size > 0,
			!relative.contains("/"), !relative.contains("\\"), relative != ".", relative != ".."
		else { return false }
		let separator = folder.contains("\\") ? "\\" : "/"
		let expected = folder + (folder.hasSuffix(separator) ? "" : separator) + relative
		return try await contents(folder).files.contains { $0.path.utf8.elementsEqual(expected.utf8) && $0.size == size }
	}

	/// The PUT and moviefile both derive paths from the database, even before transfer starts.
	/// A completed command can also mean a skipped source or a caught I/O failure.
	package func confirmsSettings(
		_ review: MovieSettings.Review, movie: MovieDetails, files: [MovieFile]
	) async throws -> Bool {
		guard movie.summary.tmdbId == review.original.movie.summary.tmdbId,
			review.draft.monitored == nil || movie.summary.monitored == review.draft.monitored,
			movie.metadata.path?.utf8.elementsEqual(review.path.utf8) == true,
			movie.summary.qualityProfileId == review.draft.profile,
			movie.summary.minimumAvailability == review.draft.availability.rawValue,
			movie.metadata.tags.map({ Set($0) }) == review.draft.tags else { return false }
		guard review.draft.move else { return true }
		let source = review.original.path
		guard let old = review.original.movie.metadata.movieFile, let id = old.id,
			movie.summary.movieFileId == id, files.count == 1, let file = files.first, file.id == id,
			file.relativePath == old.relativePath, file.size == old.size,
			let relative = file.relativePath, let path = file.path,
			path.utf8.elementsEqual((review.path + (review.path.contains("\\") ? "\\" : "/") + relative).utf8),
			try await absent(source),
			try await onDisk(file, in: review.path)
		else { return false }
		return true
	}
}
