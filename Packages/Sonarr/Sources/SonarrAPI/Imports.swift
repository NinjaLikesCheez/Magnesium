import Foundation

public enum ImportSource: Equatable, Sendable {
	case folder(String)
	case download(String, String?)
	case library(Int, Int?)
	public var path: String? {
		switch self {
		case .folder(let path), .download(_, let path?): path
		default: nil
		}
	}
	public var downloadID: String? {
		if case .download(let id, _) = self { return id }
		return nil
	}
}

public struct ImportRow: Decodable, Identifiable, Sendable {
	public struct Rejection: Decodable, Sendable { public let reason: String; public let type: String? }
	public var id: String { path }
	public let path: String
	public var name, relativePath, folderName, downloadId, releaseGroup, releaseType: String?
	public var episodeFileId, seasonNumber, customFormatScore, indexerFlags: Int?
	public var size: Int64?
	public var series: Series?
	public var episodes: [Episode]?
	public var quality: EpisodeFile.Quality?
	public var languages, customFormats: [Named]?
	public var rejections: [Rejection]?
	public var matched: Bool { series != nil && episodes?.isEmpty == false }
	public var blocked: Bool { rejections?.isEmpty == false }
}

extension Client {
	public func preview(_ source: ImportSource, filterExisting: Bool) async throws -> [ImportRow] {
		let result: [ImportRow]
		// Sonarr switches to existing library files whenever seriesId is supplied.
		switch source {
		case .library(let id, let season):
			result = try await decode(.getManualImport(seriesId: id, seasonNumber: season))
		case .folder(let value), .download(let value, _):
			guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.path }
			result = try await decode(
				.getManualImport(
					folder: source.downloadID == nil ? value : nil, downloadId: source.downloadID,
					filterExistingFiles: filterExisting))
		}
		var seen = Set<String>()
		return result.compactMap { row in
			guard !row.path.isEmpty, seen.insert(row.path).inserted else { return nil }
			var copy = row
			copy.downloadId = source.downloadID ?? row.downloadId
			return copy
		}
	}
	public func scan(_ source: ImportSource) async throws -> SonarrJob {
		guard let path = source.path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
			throw Failure.path
		}
		struct Scan: Encodable {
			let name = "DownloadedEpisodesScan"
			let path: String
			let importMode = "auto"
			let downloadClientId: String?
		}
		let command = Scan(path: path, downloadClientId: source.downloadID)
		return try await submitCommand(JSONEncoder().encode(command))
	}
}
