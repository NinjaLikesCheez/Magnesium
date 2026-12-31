import Foundation

package struct FileOptions: Sendable {
	package let qualities: [ReleaseResult.QualityModel.Quality]
	package let languages: [ReleaseResult.Language]
}

package struct FileCorrection: Sendable {
	package let original: MovieFile
	package var quality: Int
	package var languages: Set<Int>
	package var edition: String

	package init(_ file: MovieFile) {
		original = file
		quality = file.quality?.quality?.id ?? 0
		languages = Set(file.languages?.compactMap(\.id) ?? [])
		edition = file.edition ?? ""
	}

	package func matches(_ file: MovieFile) -> Bool {
		quality == file.quality?.quality?.id && languages == Set(file.languages?.compactMap(\.id) ?? [])
			&& edition == (file.edition ?? "") && original.quality?.revision == file.quality?.revision
	}

	package func valid(_ options: FileOptions) -> Bool {
		original.indexerFlags != nil && !matches(original) && options.qualities.contains { $0.id == quality }
			&& !languages.isEmpty && languages.isSubset(of: options.languages.compactMap(\.id))
	}
}

extension MovieFile {
	package func sameFile(as other: Self) -> Bool {
		id == other.id && movieId == other.movieId && size == other.size && dateAdded == other.dateAdded
			&& path.map { Data($0.utf8) } == other.path.map { Data($0.utf8) }
			&& relativePath.map { Data($0.utf8) } == other.relativePath.map { Data($0.utf8) }
	}
}

extension RadarrClient {
	/// The controller also assigns indexer flags unconditionally, so carry them through.
	/// Never serialize the lossy display representation of mediaInfo back to Radarr.
	package func correctFile(_ draft: FileCorrection, options: FileOptions) async throws {
		struct Update: Encodable, Sendable {
			let id, movieId, indexerFlags: Int
			let quality: ReleaseResult.QualityModel
			let languages: [ReleaseResult.Language]
			let edition: String
		}
		guard let id = draft.original.id, validID(id), let movie = draft.original.movieId, validID(movie),
			let flags = draft.original.indexerFlags, draft.valid(options),
			let quality = options.qualities.first(where: { $0.id == draft.quality })
		else { throw RadarrError.validation }
		let body = Update(
			id: id, movieId: movie, indexerFlags: flags,
			quality: .init(quality: quality, revision: draft.original.quality?.revision),
			languages: options.languages.filter { draft.languages.contains($0.id ?? 0) }, edition: draft.edition)
		let reply: MovieFile = try await put("moviefile/\(id)", body: body, expectedStatus: 202)
		guard reply.id == id, reply.movieId == movie else { throw RadarrWriteError.uncertain }
	}
}
