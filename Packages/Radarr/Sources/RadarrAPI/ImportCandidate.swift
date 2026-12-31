import Foundation

package enum ImportSource: Sendable {
	case folder(String)
	case download(QueueItem)
}

/// The server's numeric ID is a truncated hash. Use the opaque path for row identity instead.
package struct ImportCandidate: Decodable, Sendable, Identifiable, Equatable {
	package struct Movie: Decodable, Sendable, Equatable {
		package let id, year, movieFileId: Int?
		package let title: String?
		package let hasFile: Bool?
	}

	package struct Rejection: Decodable, Sendable, Equatable {
		package let reason, type: String?
	}

	package var id: Data { Data(path.utf8) }
	package let path: String
	package let relativePath, folderName, name, releaseGroup, downloadId: String?
	package let movie: Movie?
	package let movieId, movieFileId, indexerFlags, customFormatScore: Int?
	package let size: Int64?
	package let quality: ReleaseResult.QualityModel?
	package let languages: [ReleaseResult.Language]?
	package let rejections: [Rejection]?
}

extension RadarrClient {
	package func importCandidates(from source: ImportSource, filterExistingFiles: Bool) async throws -> [ImportCandidate] {
		let scope: URLQueryItem
		switch source {
		case .folder(let path): scope = URLQueryItem(name: "folder", value: path)
		case .download(let item): scope = URLQueryItem(name: "downloadId", value: item.downloadId)
		}
		guard scope.value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
			throw RadarrError.validation
		}
		let rows: [ImportCandidate] = try await get("manualimport", query: [
			scope, URLQueryItem(name: "filterExistingFiles", value: String(filterExistingFiles)),
		])
		guard rows.allSatisfy({ !$0.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
			Set(rows.map(\.id)).count == rows.count else { throw RadarrError.invalidResponse }
		return rows
	}
}
