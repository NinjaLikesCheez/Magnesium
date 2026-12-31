import Foundation

package struct ImportOptions: Sendable {
	package let movies: [MovieSummary]
	package let qualities: [ReleaseResult.QualityModel.Quality]
	package let languages: [ReleaseResult.Language]
}

package struct ImportEdit: Identifiable, Sendable {
	package let item: ImportCandidate
	package var id: Data { item.id }
	package var included = false
	package var movieId, qualityId: Int
	package var languages: Set<Int>
	package var releaseGroup: String

	package init(_ item: ImportCandidate) {
		self.item = item
		movieId = item.movie?.id ?? 0
		qualityId = item.quality?.quality?.id ?? 0
		languages = Set(item.languages?.compactMap(\.id).filter { $0 > 0 } ?? [])
		releaseGroup = item.releaseGroup ?? ""
	}

	package func valid(for options: ImportOptions) -> Bool {
		(item.movieFileId ?? 0) == 0 && (item.size ?? 0) > 0
			&& options.movies.contains { $0.id == movieId }
			&& options.qualities.contains { $0.id == qualityId }
			&& !languages.isEmpty && languages.isSubset(of: options.languages.compactMap(\.id))
	}
}

extension RadarrClient {
	package func importOptions() async throws -> ImportOptions {
		let movies = try await self.movies()
		let options = try await fileOptions()
		return ImportOptions(movies: movies, qualities: options.qualities, languages: options.languages)
	}

	package func fileOptions() async throws -> FileOptions {
		let definitions: [ReleaseResult.QualityModel] = try await get("qualitydefinition")
		let choices: [ReleaseResult.Language] = try await get("language")
		let qualities = definitions.compactMap(\.quality).filter { ($0.id ?? 0) > 0 && $0.name?.isEmpty == false }
		let languages = choices.filter { ($0.id ?? 0) > 0 && $0.name?.isEmpty == false }
		guard !qualities.isEmpty, !languages.isEmpty,
			Set(qualities.map(\.id)).count == qualities.count, Set(languages.map(\.id)).count == languages.count
		else { throw RadarrError.invalidResponse }
		return FileOptions(qualities: qualities, languages: languages)
	}

	/// ManualImportController returns the re-evaluated list, not a command or a receipt.
	package func reprocess(_ edits: [ImportEdit], options: ImportOptions) async throws -> [ImportCandidate] {
		guard !edits.isEmpty, Set(edits.map(\.movieId)).count == edits.count,
			Set(edits.map(\.id)).count == edits.count else { throw RadarrError.validation }
		let inputs = try edits.map { edit -> ImportFile in
			guard edit.included, edit.valid(for: options),
				let quality = options.qualities.first(where: { $0.id == edit.qualityId }) else { throw RadarrError.validation }
			return ImportFile(
				path: edit.item.path, movieId: edit.movieId, folderName: nil, downloadId: edit.item.downloadId,
				releaseGroup: edit.releaseGroup, indexerFlags: edit.item.indexerFlags ?? 0,
				quality: .init(quality: quality, revision: edit.item.quality?.revision),
				languages: options.languages.filter { edit.languages.contains($0.id ?? 0) })
		}
		let rows: [ImportCandidate] = try await post("manualimport", body: inputs, expectedStatus: 200)
		guard rows.count == inputs.count else { throw RadarrError.invalidResponse }
		return try inputs.map { input in
			guard let row = rows.first(where: { $0.id == input.id }), row.movieId == input.movieId,
				row.movie?.id == input.movieId, row.movie?.title?.isEmpty == false,
				row.downloadId.map({ Data($0.utf8) }) == input.downloadId.map({ Data($0.utf8) }),
				row.quality?.quality?.id == input.quality.quality?.id, row.quality?.quality?.name?.isEmpty == false,
				row.languages?.allSatisfy({ $0.name?.isEmpty == false }) == true,
				row.languages?.map(\.id) == input.languages.map(\.id), row.indexerFlags != nil,
				row.rejections != nil else { throw RadarrError.invalidResponse }
			return row
		}
	}
}

package struct ImportFile: Codable, Hashable, Sendable, Identifiable {
	package var id: Data { Data(path.utf8) }
	package let path: String
	package let movieId: Int
	let folderName, downloadId, releaseGroup: String?
	let indexerFlags: Int
	let quality: ReleaseResult.QualityModel
	let languages: [ReleaseResult.Language]
}

package struct ReviewedImport: Hashable, Sendable {
	package enum Mode: String, Sendable { case copy, move }
	private let revision: UUID
	package let target: DownloadScan
	package let mode: Mode
	package let files: [ImportFile]
	package let previous: [Int: Int]
	package let replacementPaths: [String]
	package let sizes: [Int: Int64]

	package init?(
		revision: UUID, target: DownloadScan, mode: Mode, edits: [ImportEdit], rows: [ImportCandidate],
		previous: [Int: Int], replacementPaths: [String]
	) {
		guard !edits.isEmpty, edits.count == rows.count, Set(edits.map(\.movieId)).count == edits.count,
			replacementPaths.count == previous.values.filter({ $0 > 0 }).count,
			Set(edits.map(\.id)).count == edits.count else { return nil }
		var files: [ImportFile] = []
		var sizes: [Int: Int64] = [:]
		for (edit, row) in zip(edits, rows) {
			guard edit.included, row.id == edit.id, let size = edit.item.size, size > 0,
				row.movieId == edit.movieId, row.movie?.id == edit.movieId, edit.movieId > 0,
				row.downloadId.map({ Data($0.utf8) }) == target.downloadClientId.map({ Data($0.utf8) }),
				row.rejections?.isEmpty == true, let flags = row.indexerFlags,
				let quality = row.quality, (quality.quality?.id ?? 0) > 0,
				let languages = row.languages, !languages.isEmpty, languages.allSatisfy({ ($0.id ?? 0) > 0 }),
				previous[edit.movieId] != nil else { return nil }
			sizes[edit.movieId] = size
			files.append(ImportFile(
				path: row.path, movieId: edit.movieId, folderName: edit.item.folderName, downloadId: row.downloadId,
				releaseGroup: row.releaseGroup, indexerFlags: flags, quality: quality, languages: languages))
		}
		self.revision = revision
		self.target = target
		self.mode = mode
		self.files = files
		self.previous = previous
		self.replacementPaths = replacementPaths
		self.sizes = sizes
	}
}
