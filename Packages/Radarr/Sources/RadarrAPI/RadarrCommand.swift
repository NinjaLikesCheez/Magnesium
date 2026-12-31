import Foundation

/// Byte identity matters on remote filesystems. Queue scans require both values;
/// Radarr cannot resolve a downloadClientId into a scan path by itself.
package struct DownloadScan: Hashable, Sendable {
	package let path: String
	package let downloadClientId: String?

	package static func == (lhs: Self, rhs: Self) -> Bool {
		lhs.path.utf8.elementsEqual(rhs.path.utf8)
			&& lhs.downloadClientId.map { Data($0.utf8) } == rhs.downloadClientId.map { Data($0.utf8) }
	}

	package func hash(into hasher: inout Hasher) {
		hasher.combine(Data(path.utf8))
		hasher.combine(downloadClientId.map { Data($0.utf8) })
	}

	package init?(_ source: ImportSource) {
		switch source {
		case .folder(let folder):
			path = folder
			downloadClientId = nil
		case .download(let item):
			guard item.status == "completed", (item.sizeleft ?? 0) == 0,
				!["downloading", "importing", "imported"].contains(item.trackedDownloadState ?? ""),
				let id = item.downloadId, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
				let output = item.outputPath else { return nil }
			path = output
			downloadClientId = id
		}
		guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
	}
}

/// Closed set: never interpret a server-provided name or an empty selection as a command.
package enum CommandRequest: Hashable, Sendable {
	case moviesSearch(Set<Int>)
	case missingMoviesSearch
	case cutoffUnmetMoviesSearch
	case refreshCollections
	case resetQualityDefinitions
	case refreshMovie(Int), rescanMovie(Int)
	case renameFile(MovieRename.Review)
	case downloadedMoviesScan(DownloadScan)
	case manualImport(ReviewedImport)

	package var maintenanceID: Int? {
		switch self {
		case .refreshMovie(let id), .rescanMovie(let id): id
		case .renameFile(let review): review.movieID
		default: nil
		}
	}

	package var scan: DownloadScan? {
		if case .manualImport(let review) = self { return review.target }
		if case .downloadedMoviesScan(let scan) = self { return scan }
		return nil
	}

	fileprivate var name: String {
		switch self {
		case .moviesSearch: "MoviesSearch"
		case .missingMoviesSearch: "MissingMoviesSearch"
		case .cutoffUnmetMoviesSearch: "CutoffUnmetMoviesSearch"
		case .refreshCollections: "RefreshCollections"
		case .resetQualityDefinitions: "ResetQualityDefinitions"
		case .refreshMovie: "RefreshMovie"
		case .rescanMovie: "RescanMovie"
		case .renameFile: "RenameFiles"
		case .downloadedMoviesScan: "DownloadedMoviesScan"
		case .manualImport: "ManualImport"
		}
	}

	fileprivate struct Payload: Encodable {
		let name: String
		let movieIds: [Int]?
		var movieId: Int?
		var path, downloadClientId, importMode: String?
		var files: CommandFiles?
		var resetTitles: Bool?
	}

	fileprivate func payload() throws -> Payload {
		if self == .resetQualityDefinitions { return Payload(name: name, movieIds: nil, resetTitles: false) }
		if let id = maintenanceID {
			guard validID(id) else { throw RadarrError.validation }
			if case .renameFile(let review) = self {
				return Payload(name: name, movieIds: nil, movieId: id, files: .ids([review.fileID]))
			}
			if case .refreshMovie = self { return Payload(name: name, movieIds: [id]) }
			return Payload(name: name, movieIds: nil, movieId: id)
		}
		if case .manualImport(let review) = self {
			return Payload(name: name, movieIds: nil, importMode: review.mode.rawValue, files: .imports(review.files))
		}
		if let scan {
			return Payload(
				name: name, movieIds: nil, path: scan.path, downloadClientId: scan.downloadClientId, importMode: "auto")
		}
		if case .moviesSearch(let ids) = self {
			guard !ids.isEmpty, ids.allSatisfy({ $0 > 0 && Int32(exactly: $0) != nil }) else {
				throw RadarrError.validation
			}
			return Payload(name: name, movieIds: ids.sorted())
		}
		return Payload(name: name, movieIds: nil)
	}
}

package struct RadarrCommand: Equatable, Sendable {
	package enum Status: String, Decodable, Sendable {
		case queued, started, completed, failed, aborted, cancelled, orphaned
	}

	package let id: Int
	package let status: Status

	fileprivate init?(_ resource: CommandResource, matching request: CommandRequest) {
		guard resource.id > 0, resource.name == request.name else { return nil }
		if case .refreshMovie(let id) = request, resource.body?.movieIds != [id] { return nil }
		if case .rescanMovie(let id) = request, resource.body?.movieId != id { return nil }
		if case .renameFile(let review) = request {
			guard resource.body?.movieId == review.movieID, case .ids(let ids) = resource.body?.files,
				ids == [review.fileID] else { return nil }
		}
		if case .manualImport(let review) = request {
			guard let body = resource.body, body.importMode == review.mode.rawValue,
				case .imports(let files) = body.files, files == review.files,
				files.map(\.id) == review.files.map(\.id) else { return nil }
		} else if let scan = request.scan {
			guard let body = resource.body, let path = body.path, path.utf8.elementsEqual(scan.path.utf8),
				body.downloadClientId.map({ Data($0.utf8) }) == scan.downloadClientId.map({ Data($0.utf8) }),
				body.importMode == nil || body.importMode == "auto" else { return nil }
		}
		if request == .refreshCollections, resource.body?.collectionIds?.isEmpty == false { return nil }
		if request == .resetQualityDefinitions, resource.body?.resetTitles != false { return nil }
		if case .moviesSearch(let ids) = request {
			guard let returned = resource.body?.movieIds, Set(returned) == ids else { return nil }
		}
		id = Int(resource.id)
		status = resource.status == .completed && resource.result == .unsuccessful ? .failed : resource.status
	}
}

private enum CommandFiles: Codable, Sendable {
	case ids([Int]), imports([ImportFile])

	init(from decoder: any Decoder) throws {
		let value = try decoder.singleValueContainer()
		if let ids = try? value.decode([Int].self) {
			self = .ids(ids)
		} else {
			self = .imports(try value.decode([ImportFile].self))
		}
	}

	func encode(to encoder: any Encoder) throws {
		var value = encoder.singleValueContainer()
		switch self {
		case .ids(let ids): try value.encode(ids)
		case .imports(let files): try value.encode(files)
		}
	}
}

private struct CommandResource: Decodable, Sendable {
	struct Body: Decodable {
		let movieIds, collectionIds: [Int]?
		let resetTitles: Bool?
		let movieId: Int?
		let files: CommandFiles?
		let path, downloadClientId, importMode: String?
	}
	enum Result: String, Decodable { case successful, unsuccessful, unknown }
	let id: Int32
	let name: String
	let body: Body?
	let status: RadarrCommand.Status
	let result: Result?
}

extension RadarrClient {
	package func submit(_ request: CommandRequest) async throws -> RadarrCommand {
		if case .renameFile(let review) = request {
			guard try await renamePreview(review.movieID).review == review else { throw RadarrError.validation }
		}
		let resource: CommandResource
		do {
			let strict = request == .refreshCollections || request == .resetQualityDefinitions
				|| request.scan != nil || request.maintenanceID != nil
			let expectedStatus = strict ? 201 : nil
			resource = try await post("command", body: request.payload(), expectedStatus: expectedStatus)
		} catch RadarrError.http(404) {
			// StartCommand calls Created(id) *after* Push. A missing resource is not a rejection.
			throw RadarrWriteError.uncertain
		}
		guard let command = RadarrCommand(resource, matching: request) else { throw RadarrWriteError.uncertain }
		return command
	}

	package func command(_ id: Int, matching request: CommandRequest) async throws -> RadarrCommand {
		guard id > 0, Int32(exactly: id) != nil else { throw RadarrError.validation }
		let resource: CommandResource = try await get("command/\(id)")
		guard let command = RadarrCommand(resource, matching: request), command.id == id else {
			throw RadarrError.invalidResponse
		}
		return command
	}

	/// Radarr 7's RemoveIfQueued returns conflict if execution won the race.
	package func cancel(_ command: RadarrCommand) async throws {
		guard command.status == .queued else { throw RadarrError.validation }
		try await delete("command/\(command.id)", expectedStatus: 200)
	}
}
