import SonarrAPI
import SwiftUI

struct SeriesHeader: View {
	let show: Series
	let library: Library
	let toggle: () -> Void
	let information: () -> Void

	@Environment(\.scenePhase) private var phase
	@State private var backdrop: CGImage?
	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			SeriesHero(
				title: show.title,
				facts: [show.subtitle, show.network, show.runtime.flatMap { $0 > 0 ? "\($0) min" : nil }, show.certification],
				overview: show.overview
			) {
				if let backdrop { Image(decorative: backdrop, scale: 1).resizable().scaledToFill() }
			} poster: {
				Poster(id: show.id, library: library)
			}
			ViewThatFits(in: .horizontal) {
				HStack { controls }
				VStack(alignment: .leading) { controls }
			}.padding(.horizontal, 20)
		}.labelStyle(.titleAndIcon)
			.task(id: phase == .active ? show.id : nil) {
				guard phase == .active else { return }
				let image = try? await library.covers.image(show.id, client: library.client, kind: .fanart)
				if !Task.isCancelled { backdrop = image }
			}
	}
}

extension SeriesHeader {
	@ViewBuilder private var controls: some View {
		let busy = library.isMonitoring(show.id, .series(!show.monitored))
		Button(action: toggle) {
			Label(show.monitored ? "Monitored" : "Unmonitored", systemImage: show.monitored ? "bookmark.fill" : "bookmark")
				.font(.subheadline).frame(minHeight: 44)
		}.buttonStyle(.borderless).disabled(busy).actionProgress(busy, "Updating monitoring")
		Spacer(minLength: 8)
		Button(action: information) {
			Label("More Info", systemImage: "info.circle").font(.subheadline).frame(minHeight: 44)
		}.buttonStyle(.borderless)
	}
}

struct AddSeriesHeader: View {
	let show: LookupHit.Record
	var body: some View {
		let count = show.seasons?.filter { $0.seasonNumber > 0 }.count
		SeriesHero(
			title: show.title,
			facts: [
				show.year.map(String.init), show.status?.capitalized, show.network, show.originalLanguage?.name,
				count.map { $0 == 1 ? "1 season" : "\($0) seasons" },
			], overview: show.overview
		) {
			AsyncImage(url: show.fanart) { phase in
				if let image = phase.image { image.resizable().scaledToFill() }
			}
		} poster: {
			AsyncImage(url: show.poster) { image in
				image.resizable().scaledToFill()
			} placeholder: {
				Color.white.opacity(0.1).overlay { Image(systemName: "tv") }
			}
		}
	}
}

struct SeriesHero<Backdrop: View, Cover: View>: View {
	let title: String
	let facts: [String?]
	let overview: String?
	@ViewBuilder let backdrop: () -> Backdrop
	@ViewBuilder let poster: () -> Cover
	@Environment(\.dynamicTypeSize) private var size
	@State private var expanded = false
	@State private var captionHeight: CGFloat = 0
	@State private var fullHeight: CGFloat = 0
	@State private var limitedHeight: CGFloat = 0

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			let layout =
				size.isAccessibilitySize
				? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
				: AnyLayout(HStackLayout(alignment: .bottom, spacing: 16))
			layout {
				poster().frame(width: 96, height: 144).clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
				VStack(alignment: .leading, spacing: 6) {
					Text(title).font(.title.bold()).accessibilityAddTraits(.isHeader)
					Text(facts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).font(
						.subheadline.weight(.medium)
					).foregroundStyle(.white.opacity(0.9))
				}.fixedSize(horizontal: false, vertical: true)
					.onGeometryChange(for: CGFloat.self) {
						$0.size.height
					} action: {
						captionHeight = $0
					}
			}
			.foregroundStyle(.white)
			.padding(20)
			.frame(maxWidth: .infinity, minHeight: 350, alignment: .bottomLeading)
			.background {
				Color(white: 0.18).overlay { backdrop() }.clipped()
					.overlay { HeroFade(captionHeight: captionHeight) }
					.accessibilityHidden(true)
			}
			if let overview, !overview.isEmpty {
				VStack(alignment: .leading, spacing: 0) {
					Text(overview).font(.subheadline).lineLimit(expanded || size.isAccessibilitySize ? nil : 3)
						.frame(maxWidth: .infinity, alignment: .leading)
						.background {
							Text(overview).font(.subheadline).fixedSize(horizontal: false, vertical: true)
								.onGeometryChange(for: CGFloat.self) {
									$0.size.height
								} action: {
									fullHeight = $0
								}
								.hidden()
							Text(overview).font(.subheadline).lineLimit(3).fixedSize(horizontal: false, vertical: true)
								.onGeometryChange(for: CGFloat.self) {
									$0.size.height
								} action: {
									limitedHeight = $0
								}
								.hidden()
						}
					if !size.isAccessibilitySize, fullHeight > limitedHeight + 1 {
						Button(expanded ? "Show Less" : "Show More") { expanded.toggle() }
							.font(.subheadline.weight(.medium)).frame(minHeight: 44).buttonStyle(.borderless)
					}
				}

				.padding(.horizontal, 20)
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

struct HeroFade: View {
	let captionHeight: CGFloat
	@Environment(\.accessibilityReduceTransparency) private var reduceTransparency
	@Environment(\.colorSchemeContrast) private var contrast
	var body: some View {
		GeometryReader { proxy in
			let start = Self.fadeStart(height: proxy.size.height, caption: captionHeight)
			let emphasized = reduceTransparency || contrast == .increased
			if !reduceTransparency {
				Rectangle().fill(.ultraThinMaterial)
					.mask(
						LinearGradient(
							stops: [
								.init(color: .black, location: 0),
								.init(color: .black.opacity(0.85), location: min(start, 0.22)),
								.init(color: .clear, location: min(start, 0.40)),
								.init(color: .clear, location: start),
								.init(color: .black, location: min(start + 0.36, 1)),
							], startPoint: .top, endPoint: .bottom))
			}
			LinearGradient(
				stops: [
					.init(color: .clear, location: start),
					.init(color: .black.opacity(emphasized ? 0.8 : 0.56), location: start + 0.28),
					.init(color: .black.opacity(emphasized ? 0.96 : 0.78), location: 1),
				], startPoint: .top, endPoint: .bottom)
		}.allowsHitTesting(false)
	}
	nonisolated static func fadeStart(height: CGFloat, caption: CGFloat) -> CGFloat {
		max(0, min(0.55, 1 - (caption + 120) / max(1, height)))
	}
}
