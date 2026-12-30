import CommonArrUI
import RadarrAPI
import SwiftUI

extension LookupMovie {
	var displayTitle: String {
		[title, originalTitle].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
			.first { !$0.isEmpty } ?? "TMDB \(tmdbId)"
	}

	var displayYear: String? { year.flatMap { $0 > 0 ? String($0) : nil } }

	var distinctOriginal: String? {
		guard let original = originalTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
			!original.isEmpty, original != displayTitle else { return nil }
		return original
	}

	var poster: URL? { artwork("poster", fallback: remotePoster) }
	var fanart: URL? { artwork("fanart") }

	private func artwork(_ kind: String, fallback: String? = nil) -> URL? {
		// Title results can have local cover paths; ID results can carry public URLs directly.
		let candidates = (images ?? []).filter { $0.coverType == kind }.flatMap { [$0.remoteUrl, $0.url] }
		return (candidates + [fallback]).lazy.compactMap { value -> URL? in
			guard let value else { return nil }
			return URL(string: value, encodingInvalidCharacters: false)
		}.first(where: PublicArtworkCache.accepts)
	}
}

struct MovieLookupPreview: View {
	let movie: LookupMovie
	let session: RadarrSession
	let name: String
	let openMovie: (Int) -> Void
	@State private var artwork = MediaHeroState(backdropLabel: "Movie backdrop")
	@State private var poster: CGImage?

	var body: some View {
		let runtime = movie.runtime.flatMap { $0 > 0 ? "\($0) min" : nil }
		MediaDetailList(title: movie.displayTitle, fallback: "Movie Preview", artwork: artwork) {
			MediaArtworkHero(
				title: movie.displayTitle, facts: [movie.displayYear, runtime, movie.certification], overview: movie.overview,
				artwork: artwork, poster: poster, posterLabel: "Movie poster", placeholder: "film"
			)
		} content: {
			NavigationLink {
				MovieAdd(session: session, movie: movie, name: name, openMovie: openMovie)
			} label: {
				Label("Add Movie", systemImage: "plus.circle")
			}
			Section("Movie Preview") {
				if let original = movie.distinctOriginal { LabeledContent("Original title", value: original) }
				if let title = movie.collection?.title, !title.isEmpty { LabeledContent("Collection", value: title) }
				LabeledContent("TMDB ID", value: String(movie.tmdbId))
				if let imdb = movie.imdbId, !imdb.isEmpty { LabeledContent("IMDb ID", value: imdb) }
			}
		}
		.task(id: movie.poster) {
			guard let url = movie.poster else { return }
			let image = await PublicArtworkCache.shared.image(url, maxPixels: 1080)
			if !Task.isCancelled { poster = image }
		}
		.task(id: movie.fanart) {
			guard let url = movie.fanart else { return }
			let image = await PublicArtworkCache.shared.image(url, maxPixels: 1440)
			if !Task.isCancelled { artwork.backdrop = image }
		}
	}
}
