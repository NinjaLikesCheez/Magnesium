import Foundation

package struct NamingPolicyExample: Decodable, Equatable, Sendable {
	package let movieExample: String
	package let movieFolderExample: String
}

extension MediaPolicy {
	private static let titles = [
		"Movie Title", "Movie CleanTitle", "Movie TitleThe", "Movie CleanTitleThe", "Movie OriginalTitle",
		"Movie CleanOriginalTitle",
	]
	package static let folderTokens = titles + [
		"Release Year", "ImdbId", "TmdbId", "Movie Collection", "Movie CollectionThe", "Movie CleanCollectionThe",
		"Movie Certification", "Movie TitleFirstCharacter",
	]
	package static let fileTokens = folderTokens + [
		"Edition Tags", "Quality Full", "Quality Title", "Custom Formats", "Release Group", "Original Title",
		"Original Filename", "MediaInfo Simple", "MediaInfo Full", "MediaInfo AudioCodec", "MediaInfo AudioChannels",
		"MediaInfo AudioLanguages", "MediaInfo AudioLanguagesAll", "MediaInfo SubtitleLanguages", "MediaInfo VideoCodec",
		"MediaInfo VideoBitDepth", "MediaInfo VideoDynamicRange", "MediaInfo VideoDynamicRangeType", "MediaInfo 3D",
	]

	func validateNaming() throws {
		let folder = try tokens(.movieFolderFormat, allowed: Self.folderTokens)
		let file = try tokens(.standardMovieFormat, allowed: Self.fileTokens + ["Custom Format"])
		let titles = Self.titles.map { $0.lowercased() }
		guard !folder.isDisjoint(with: titles),
			(!file.isDisjoint(with: titles) && file.contains("release year"))
				|| !file.isDisjoint(with: ["original filename", "original title"]) else { throw Invalid.format }
	}

	// Match common Radarr token separators, casing, optional punctuation and language suffixes.
	// Never expand the tokens locally: the server supplies both examples, including optional editions.
	private func tokens(_ field: Field, allowed: [String]) throws -> Set<String> {
		let format = value(field).lowercased()
			.replacingOccurrences(of: "{edition-{edition tags}}", with: "{edition tags}")
			.replacingOccurrences(of: "{imdb-{imdbid}}", with: "{imdbid}")
			.replacingOccurrences(of: "{imdbid-{imdbid}}", with: "{imdbid}")
		let matches = format.matches(of: #/\{([^{}]+)\}/#)
		guard matches.count * 2 == format.filter({ $0 == "{" || $0 == "}" }).count else { throw Invalid.format }
		let supported = Set(allowed.map { $0.lowercased() })
		return try Set(matches.map { match in
			let body = String(match.1).trimmingCharacters(in: CharacterSet(charactersIn: "- ._[]()"))
			let token = body.prefix { $0 != ":" }.split { "- ._".contains($0) }.joined(separator: " ")
			guard supported.contains(token) else { throw Invalid.format }
			return token
		})
	}
}

extension RadarrClient {
	package func namingExample(_ policy: MediaPolicy) async throws -> NamingPolicyExample {
		guard policy.kind == .naming else { throw RadarrError.validation }
		// Id zero tells Radarr to ignore the other query items and sample the saved config instead.
		let fields = MediaPolicy.Field.allCases.filter { $0.kind == .naming }
		let query = [URLQueryItem(name: "id", value: String(policy.id))]
			+ fields.map { URLQueryItem(name: $0.rawValue, value: policy.value($0)) }
		let example: NamingPolicyExample = try await get("config/naming/examples", query: query)
		guard !example.movieExample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
			!example.movieFolderExample.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		else { throw RadarrError.invalidResponse }
		return example
	}
}
