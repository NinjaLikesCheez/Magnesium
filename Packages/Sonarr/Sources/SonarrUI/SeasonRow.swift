import CommonArrUI
import SonarrAPI
import SwiftUI

enum SeasonScope: Hashable, Identifiable {
	case all
	case season(Int)

	var id: Self { self }
	var number: Int? {
		if case .season(let number) = self { return number }
		return nil
	}
	var title: String {
		switch self {
		case .all: "All Seasons"
		case .season(0): "Specials"
		case .season(let number): "Season \(number)"
		}
	}
	func search(_ show: Series) -> SearchTarget {
		SearchTarget(command: .series(show.id, season: number), label: show.title + " · " + title)
	}
}

// Sonarr can return season metadata before the first episode exists, or episodes without metadata.
struct SeasonGroup: Identifiable {
	let id: Int
	let season: Season?
	let episodes: [Episode]
	var scope: SeasonScope { .season(id) }
	var monitored: Bool { season?.monitored ?? episodes.contains(where: \.monitored) }
	var mixed: Bool { episodes.contains(where: \.monitored) && episodes.contains { !$0.monitored } }
	var premiere: Date? { episodes.lazy.compactMap(\.airtime).first }

	static func groups(show: Series, episodes: [Episode], scope: SeasonScope = .all) -> [Self] {
		let rows = Dictionary(grouping: episodes, by: \.seasonNumber)
		let seasons = Dictionary(
			(show.seasons ?? []).map { ($0.seasonNumber, $0) }, uniquingKeysWith: { first, _ in first })
		let numbers = Set(rows.keys).union(seasons.keys).filter { scope == .all || scope.number == $0 }
		return numbers.sorted(by: >).map {
			Self(id: $0, season: seasons[$0], episodes: rows[$0] ?? [])
		}
	}
}

struct SeasonRow: View {
	let show: Series
	let library: Library
	let group: SeasonGroup?
	let episodes: [Episode]?
	@Environment(\.dynamicTypeSize) private var size

	var body: some View {
		let stats = group == nil ? show.statistics : group?.season?.statistics
		HStack(spacing: 14) {
			if let group, !size.isAccessibilitySize {
				poster(group.season)
					.frame(width: 68, height: 102)
					.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
					.opacity(group.monitored ? 1 : 0.65)
					.accessibilityHidden(true)
			}
			VStack(alignment: .leading, spacing: 4) {
				Text((group?.scope ?? .all).title).font(.headline)
				if let date = group?.premiere {
					Text(date, format: .dateTime.month(.abbreviated).day().year().hour().minute())
						.foregroundStyle(.secondary)
				}
				if let bytes = stats?.sizeOnDisk {
					Text(bytes, format: .byteCount(style: .file)).foregroundStyle(.secondary)
				}
				Availability(stats: stats, episodes: episodes.map { group?.episodes ?? $0 })
			}
			.font(.subheadline)
			.frame(maxWidth: .infinity, alignment: .leading)
		}
		.contentShape(Rectangle())
		.accessibilityElement(children: .combine)
	}

	@ViewBuilder private func poster(_ season: Season?) -> some View {
		if let url = season?.images?.compactMap(\.address).first {
			PublicArtwork(url: url, maxPixels: 400) { image in
				image.resizable().scaledToFill()
			} placeholder: {
				Poster(id: show.id, library: library)
			}
		} else {
			Poster(id: show.id, library: library)
		}
	}
}

private struct Availability: View {
	let stats: ProgressStats?
	let episodes: [Episode]?
	@Environment(\.colorScheme) private var scheme

	var body: some View {
		if let stats {
			value(available: stats.episodeFileCount, total: stats.episodeCount)
		} else if let episodes {
			value(available: episodes.count(where: \.hasFile), total: episodes.count)
		}
	}

	@ViewBuilder private func value(available: Int, total: Int) -> some View {
		if total > 0 {
			let fraction = min(1, Double(available) / Double(total))
			let percent = fraction.formatted(.percent.precision(.fractionLength(0)))
			let complete: Color = scheme == .dark ? .mint : Color(red: 0, green: 0.43, blue: 0.35)
			let incomplete: Color = scheme == .dark ? .orange : Color(red: 0.64, green: 0.29, blue: 0)
			ViewThatFits(in: .horizontal) {
				Text("\(percent) · \(available)/\(total) episodes available")
				Text("\(percent) · \(available)/\(total) available")
			}
			.font(.footnote.weight(.semibold))
			.foregroundStyle(fraction == 1 ? complete : incomplete)
			.accessibilityLabel("\(available) of \(total) episodes available")
		} else {
			Text("No episodes aired").font(.footnote).foregroundStyle(.secondary)
		}
	}
}

struct EpisodeRow: View {
	let episode: Episode
	let type: String?
	let quality: String?
	@Environment(\.dynamicTypeSize) private var size

	var body: some View {
		HStack(spacing: 12) {
			if !size.isAccessibilitySize, let url = episode.images?.compactMap(\.address).first {
				PublicArtwork(url: url, maxPixels: 384) { image in
					image.resizable().scaledToFill()
				} placeholder: {
					Color.secondary.opacity(0.1).overlay { Image(systemName: "film").foregroundStyle(.secondary) }
				}
				.frame(width: 96, height: 64).clipShape(RoundedRectangle(cornerRadius: 10)).accessibilityHidden(true)
			}
			VStack(alignment: .leading, spacing: 5) {
				ViewThatFits(in: .horizontal) {
					HStack(spacing: 6) { metadata(inline: true) }
					VStack(alignment: .leading, spacing: 3) { metadata(inline: false) }
				}.font(.caption).foregroundStyle(.secondary)
				Text(episode.title ?? "Untitled").font(.headline)
				EpisodeStatus(episode: episode, quality: quality).labelStyle(StatusStyle())
			}.frame(maxWidth: .infinity, alignment: .leading)
		}.padding(.vertical, 6).contentShape(Rectangle()).accessibilityElement(children: .combine)
	}

	private struct StatusStyle: LabelStyle {
		func makeBody(configuration: Configuration) -> some View {
			HStack(spacing: 5) {
				configuration.icon
				configuration.title
			}.font(.footnote.weight(.medium))
		}
	}

	@ViewBuilder private func metadata(inline: Bool) -> some View {
		Text(episode.numbering(type: type)).fontWeight(.semibold).monospacedDigit()
		if type != "daily" || episode.airDate == nil {
			if inline, episode.airDate != nil || episode.airDateUtc != nil { Text("·") }
			if let date = episode.airtime {
				Text(date, format: .dateTime.day().month(.abbreviated).year())
			} else if let date = episode.airDate {
				Text(date)
			}
		}
	}
}
