import SonarrAPI
import SwiftUI

enum SeasonSelection {
	static func resolve(_ selection: Int?, available: [Int]) -> Int? {
		if let selection, available.contains(selection) { return selection }
		return available.max()
	}
}

struct SeriesHeader: View {
	let show: Series
	let library: Library
	@Environment(\.dynamicTypeSize) private var size
	var body: some View {
		let layout =
			size.isAccessibilitySize
			? AnyLayout(VStackLayout(alignment: .leading))
			: AnyLayout(HStackLayout(spacing: 16))
		layout {
			Poster(id: show.id, library: library).frame(width: 105)
			VStack(alignment: .leading, spacing: 6) {
				Text(show.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
				Text(show.subtitle).font(.subheadline).foregroundStyle(.secondary)
				Label(
					show.monitored ? "Monitored" : "Unmonitored", systemImage: show.monitored ? "bookmark.fill" : "bookmark.slash"
				)
				.font(.caption)
				EpisodeProgress(stats: show.statistics)
			}
		}.padding(.vertical, 6)
	}
}

struct Synopsis: View {
	let text: String
	@State private var expanded = false
	var body: some View {
		if text.count > 180 {
			DisclosureGroup("Synopsis", isExpanded: $expanded) { Text(text) }
		} else {
			Text(text)
		}
	}
}

struct EpisodeStatus: View {
	let episode: Episode
	var body: some View {
		let availability = episode.availability(at: .now)
		let symbol =
			episode.hasFile ? "checkmark.circle.fill" : (availability == "Unaired" ? "clock" : "exclamationmark.circle")
		Label {
			Text(availability)
		} icon: {
			Image(systemName: symbol).foregroundStyle(episode.hasFile ? Color.teal : .secondary)
		}.font(.subheadline)
	}
}
