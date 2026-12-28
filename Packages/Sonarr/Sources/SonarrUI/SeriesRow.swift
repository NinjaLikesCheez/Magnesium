import SonarrAPI
import SwiftUI

extension Series {
	var nextDate: Date? {
		guard let nextAiring else { return nil }
		return (try? Date(nextAiring, strategy: .iso8601))
			?? (try? Date(nextAiring, strategy: .iso8601.time(includingFractionalSeconds: true)))
	}
	var subtitle: String {
		[year.map(String.init), status?.capitalized].compactMap { $0 }.joined(separator: " · ")
	}
}

struct SeriesRow: View {
	let show: Series
	let model: Library
	let grid: Bool
	@Environment(\.dynamicTypeSize) private var size
	var body: some View {
		let layout =
			grid || size.isAccessibilitySize
			? AnyLayout(VStackLayout(alignment: .leading, spacing: 9))
			: AnyLayout(HStackLayout(spacing: 14))
		layout {
			Poster(id: show.id, library: model)
				.frame(width: grid ? nil : 80)
				.overlay(alignment: .topTrailing) {
					if !show.monitored {
						Image(systemName: "bookmark.slash.fill").font(.caption)
							.padding(7).background(.regularMaterial, in: Circle()).padding(6).accessibilityHidden(true)
					}
				}
			VStack(alignment: .leading, spacing: 4) {
				Text(show.title).font(.headline).fixedSize(horizontal: false, vertical: true)
				Text(show.subtitle).font(.subheadline).foregroundStyle(.secondary)
				EpisodeProgress(stats: show.statistics)
				if let date = show.nextDate {
					Label {
						Text(date, format: .dateTime.month(.abbreviated).day().hour().minute())
					} icon: {
						Image(systemName: "calendar")
					}
					.accessibilityLabel("Next airing: \(date.formatted(date: .abbreviated, time: .shortened))")
				}
				if let bytes = show.statistics?.sizeOnDisk {
					Text(bytes, format: .byteCount(style: .file)).foregroundStyle(.secondary)
				}
			}.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
			if !grid && !size.isAccessibilitySize {
				Image(systemName: "chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
			}
		}
		.contentShape(Rectangle())
		.accessibilityElement(children: .combine)
		.accessibilityValue(show.monitored ? "Monitored" : "Unmonitored")
	}

}

struct EpisodeProgress: View {
	let stats: ProgressStats?
	var body: some View {
		if let stats, let fraction = stats.fraction {
			VStack(alignment: .leading, spacing: 5) {
				ProgressView(value: fraction).tint(stats.missing > 0 ? .orange : .teal)
					.accessibilityHidden(true)
				if stats.missing > 0 {
					Label("\(stats.missing) missing", systemImage: "exclamationmark.circle")
				} else {
					Label("Up to date", systemImage: "checkmark.circle")
				}
			}.font(.caption.weight(.medium)).padding(.vertical, 2)
				.accessibilityElement(children: .combine)
		} else if stats != nil {
			Text("No episodes aired").font(.caption).foregroundStyle(.secondary)
		}
	}
}
