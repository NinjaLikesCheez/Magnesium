import CommonArrUI
import SonarrAPI
import SwiftUI

struct SeriesHeader: View {
	let show: Series
	let library: Library
	let toggle: () -> Void
	let information: () -> Void

	let artwork: SeriesArtwork
	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			SeriesArtworkHero(
				id: show.id, library: library, title: show.title,
				facts: [show.subtitle, show.network, show.runtime.flatMap { $0 > 0 ? "\($0) min" : nil }, show.certification],
				overview: show.overview, artwork: artwork
			)
			ViewThatFits(in: .horizontal) {
				HStack {
					monitorButton
					Spacer(minLength: 8)
					informationButton
				}
				VStack(alignment: .leading, spacing: 8) {
					monitorButton
					informationButton
				}
			}.padding(.horizontal, 20)
		}.labelStyle(.titleAndIcon)
	}
}

struct BackdropRequest: Equatable {
	let series: Int?
	let still: URL?
}

@Observable @MainActor final class SeriesArtwork {
	let hero = MediaHeroState(backdropLabel: "Header artwork")
	var request: BackdropRequest?
	var poster: CGImage?
}

struct SeriesArtworkHero: View {
	let id: Int?
	let library: Library
	let title: String
	let facts: [String?]
	var overview: String?
	var still: URL?
	let artwork: SeriesArtwork
	@Environment(\.scenePhase) private var phase

	var body: some View {
		let request = BackdropRequest(series: id, still: still)
		MediaArtworkHero(
			title: title, facts: facts, overview: overview, artwork: artwork.hero,
			poster: artwork.poster, posterLabel: "Series poster", placeholder: id == nil ? "tray.and.arrow.down" : "tv"
		)
		.task(id: phase == .active ? request : nil) {
			guard phase == .active, !Task.isCancelled else { return }
			if artwork.request != request {
				artwork.request = request
				artwork.hero.backdrop = nil
			}
			if let still, let image = await PublicArtworkCache.shared.image(still, maxPixels: 1440) {
				if !Task.isCancelled { artwork.hero.backdrop = image }
				return
			}
			guard let id, !Task.isCancelled else { return }
			let image = try? await library.covers.image(id, client: library.client, kind: .fanart)
			if !Task.isCancelled { artwork.hero.backdrop = image }
		}
		.task(id: phase == .active ? id : nil) {
			guard phase == .active, let id else { return }
			let image = try? await library.covers.image(id, client: library.client)
			if !Task.isCancelled { artwork.poster = image }
		}
	}
}

struct ArtworkDetailList<Header: View, Content: View>: View {
	let title: String
	let fallback: LocalizedStringKey
	@ViewBuilder let header: (SeriesArtwork) -> Header
	@ViewBuilder let content: () -> Content
	@State private var artwork = SeriesArtwork()

	var body: some View {
		MediaDetailList(title: title, fallback: fallback, artwork: artwork.hero) {
			header(artwork)
		} content: {
			content()
		}
	}
}

extension SeriesHeader {
	@ViewBuilder private var monitorButton: some View {
		let busy = library.isMonitoring(show.id, .series(!show.monitored))
		Button(action: toggle) {
			Label(show.monitored ? "Monitored" : "Unmonitored", systemImage: show.monitored ? "bookmark.fill" : "bookmark")
				.font(.subheadline).frame(minHeight: 44)
		}.buttonStyle(.borderless).disabled(busy).actionProgress(busy, "Updating monitoring")
	}

	private var informationButton: some View {
		Button(action: information) {
			Label("More Info", systemImage: "info.circle").font(.subheadline).frame(minHeight: 44)
		}.buttonStyle(.borderless)
	}
}

struct AddSeriesHeader: View {
	let show: LookupHit.Record
	var body: some View {
		let count = show.seasons?.filter { $0.seasonNumber > 0 }.count
		MediaHero(
			title: show.title,
			facts: [
				show.year.map(String.init), show.status?.capitalized, show.network, show.originalLanguage?.name,
				count.map { $0 == 1 ? "1 season" : "\($0) seasons" },
			], overview: show.overview
		) {
			PublicArtwork(url: show.fanart, maxPixels: 1440) { image in
				image.resizable().scaledToFill()
			} placeholder: {
				Color.clear
			}
		} poster: {
			PublicArtwork(url: show.poster, maxPixels: 640) { image in
				image.resizable().scaledToFill()
			} placeholder: {
				Color.white.opacity(0.1).overlay { Image(systemName: "tv") }
			}
		}
	}
}

struct EpisodeStatus: View {
	let episode: Episode
	var quality: String?
	var body: some View {
		let availability = episode.availability(at: .now)
		let symbol =
			episode.hasFile ? "checkmark.circle.fill" : (availability == "Unaired" ? "clock" : "exclamationmark.circle")
		Label {
			Text(quality ?? availability)
		} icon: {
			Image(systemName: symbol).foregroundStyle(
				episode.hasFile ? Color.teal : availability == "Missing" ? Color.orange : Color.secondary)
		}.font(.subheadline).accessibilityLabel([availability, quality].compactMap { $0 }.joined(separator: ", "))
	}
}
