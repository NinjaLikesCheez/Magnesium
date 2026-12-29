import SonarrAPI
import SwiftUI

struct SeasonExpansion {
	private(set) var open: Set<Int> = []
	mutating func toggle(_ number: Int) {
		if !open.insert(number).inserted { open.remove(number) }
	}
	func allOpen(_ numbers: [Int]) -> Bool {
		!numbers.isEmpty && open.isSuperset(of: numbers)
	}
	mutating func toggleAll(_ numbers: [Int]) {
		open = allOpen(numbers) ? [] : Set(numbers)
	}
}

struct SeasonRow: View {
	let number: Int
	let season: Season?
	let episodes: [Episode]
	let expanded: Bool
	@Environment(\.dynamicTypeSize) private var size

	var body: some View {
		let stats = season?.statistics
		let layout =
			size.isAccessibilitySize
			? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
			: AnyLayout(HStackLayout(spacing: 12))
		HStack(spacing: 12) {
			if let url = season?.images?.first?.address, !size.isAccessibilitySize {
				Still(url: url).frame(width: 38, height: 57).clipShape(RoundedRectangle(cornerRadius: 5))
			}
			layout {
				VStack(alignment: .leading, spacing: 4) {
					HStack(spacing: 5) {
						Text(number == 0 ? "Specials" : "Season \(number)").font(.headline)
						if let monitored = season?.monitored {
							Image(systemName: monitored ? "bookmark.fill" : "bookmark.slash").font(.caption2).foregroundStyle(
								.secondary
							)
							.accessibilityLabel(monitored ? "Monitored" : "Unmonitored")
						}
					}
					if let bytes = stats?.sizeOnDisk, bytes > 0 {
						Text(bytes, format: .byteCount(style: .file)).font(.caption).foregroundStyle(.secondary)
					}
				}.frame(maxWidth: .infinity, alignment: .leading)
				if let stats, let fraction = stats.fraction {
					VStack(alignment: .trailing, spacing: 5) {
						Text("\(stats.episodeFileCount) / \(stats.episodeCount)")
							.font(.subheadline.monospacedDigit().weight(.medium))
							.accessibilityLabel("\(stats.episodeFileCount) of \(stats.episodeCount) episodes")
						ProgressView(value: fraction).tint(stats.missing > 0 ? .orange : .teal)
							.frame(width: 80).accessibilityHidden(true)
					}
				} else if !episodes.isEmpty {
					Text("\(episodes.count) episodes").font(.subheadline).foregroundStyle(.secondary)
				}
			}
			Image(systemName: expanded ? "chevron.down" : "chevron.forward")
				.font(.footnote.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
		}.frame(maxWidth: .infinity, minHeight: 52, alignment: .leading).padding(.vertical, 4)
			.contentShape(Rectangle()).accessibilityElement(children: .combine)
	}
}

struct EpisodeRow: View {
	let episode: Episode
	let type: String?
	let quality: String?
	@Environment(\.dynamicTypeSize) private var size
	var body: some View {
		let layout =
			size.isAccessibilitySize
			? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
			: AnyLayout(HStackLayout(spacing: 10))
		layout {
			VStack(alignment: .leading, spacing: 4) {
				Text(episode.numbering(type: type)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
				Text(episode.title ?? "Untitled").font(.body.weight(.medium))
				if let date = episode.airtime {
					Text(date, format: .dateTime.day().month(.abbreviated).year()).font(.caption).foregroundStyle(.secondary)
				}
			}.frame(maxWidth: .infinity, alignment: .leading)
			EpisodeStatus(episode: episode, quality: quality)
		}.padding(.vertical, 4).padding(.leading, 10).accessibilityElement(children: .combine)
	}
}
