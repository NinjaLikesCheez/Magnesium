import Foundation
import RadarrAPI

extension MovieDetails {
	var heroFacts: [String?] {
		let runtime = metadata.runtime.flatMap { $0 > 0 ? "\($0) min" : nil }
		return [summary.releaseYear.map(String.init), runtime, metadata.certification]
	}

	struct Release {
		let label: String
		let date: Date

		init?(_ label: String, _ raw: String?) {
			// These are calendar days, not local screening times. Keep midnight UTC on the supplied day.
			guard let raw, raw.count >= 10, !raw.hasPrefix("0001-"),
				let date = try? Date.ISO8601FormatStyle().year().month().day().parse(String(raw.prefix(10)))
			else { return nil }
			self.label = label
			self.date = date
		}

		var formatted: String {
			date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: .gmt))
		}
	}

	var releases: [Release] {
		let dates = [
			Release("In cinemas", metadata.inCinemas), Release("Digital", metadata.digitalRelease),
			Release("Physical", metadata.physicalRelease),
		].compactMap { $0 }
		if dates.isEmpty, let release = Release("Release", metadata.releaseDate) { return [release] }
		return dates.sorted { $0.date < $1.date }
	}

	var scores: [(source: String, score: String)] {
		guard let ratings = metadata.ratings else { return [] }
		let sources = [
			("IMDb", ratings.imdb), ("TMDB", ratings.tmdb), ("Trakt", ratings.trakt),
			("Metacritic", ratings.metacritic), ("Rotten Tomatoes", ratings.rottenTomatoes),
		]
		return sources.compactMap { source, rating in
			guard let value = rating?.value, value > 0 || (rating?.votes ?? 0) > 0 else { return nil }
			return (source, value.formatted(.number.precision(.fractionLength(0...2))))
		}
	}
}

extension Array where Element == MovieCredit {
	var cast: [MovieCredit] {
		filter { $0.type == "cast" && $0.personName?.isEmpty == false }
			.sorted { ($0.order ?? .max) < ($1.order ?? .max) }
	}

	var crew: [MovieCredit] { filter { $0.type == "crew" && $0.personName?.isEmpty == false } }
}
