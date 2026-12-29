import SonarrAPI
import SwiftUI

struct SeriesHeader: View {
	let show: Series
	let library: Library
	@Environment(\.dynamicTypeSize) private var size
	@Environment(\.scenePhase) private var phase
	@State private var backdrop: CGImage?
	@State private var expanded = false
	@State private var fullHeight: CGFloat = 0
	@State private var limitedHeight: CGFloat = 0

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			if let backdrop {
				Color.clear.frame(height: 156).overlay {
					Image(decorative: backdrop, scale: 1).resizable().scaledToFill()
				}.clipped().mask(LinearGradient(colors: [.black, .black, .clear], startPoint: .top, endPoint: .bottom))
					.padding(.horizontal, -20).padding(.bottom, -56).accessibilityHidden(true)
			}
			let layout =
				size.isAccessibilitySize
				? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
				: AnyLayout(HStackLayout(alignment: .top, spacing: 16))
			layout {
				Poster(id: show.id, library: library).frame(width: 116, height: 174)
				VStack(alignment: .leading, spacing: 6) {
					Text(show.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
					Text(show.subtitle).font(.subheadline).foregroundStyle(.secondary)
					if let network = show.network { Text(network).font(.subheadline.weight(.medium)) }
					if let runtime = show.runtime, runtime > 0 {
						Text(["\(runtime) min", show.certification].compactMap { $0 }.joined(separator: " · ")).font(.caption)
							.foregroundStyle(.secondary)
					}
					Label(
						show.monitored ? "Monitored" : "Unmonitored",
						systemImage: show.monitored ? "bookmark.fill" : "bookmark.slash"
					)
					.font(.caption)
					EpisodeProgress(stats: show.statistics)
				}.padding(.top, backdrop == nil || size.isAccessibilitySize ? 0 : 40)
			}
			if let overview = show.overview, !overview.isEmpty {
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
						Button(expanded ? "Show Less" : "Read More") { expanded.toggle() }
							.font(.subheadline.weight(.medium)).frame(minHeight: 44).buttonStyle(.borderless)
					}
				}
			}
		}.labelStyle(.titleAndIcon).padding(.horizontal, 20)
			.task(id: phase == .active ? show.id : nil) {
				guard phase == .active else { return }
				let image = try? await library.covers.image(show.id, client: library.client, kind: .fanart)
				if !Task.isCancelled { backdrop = image }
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
