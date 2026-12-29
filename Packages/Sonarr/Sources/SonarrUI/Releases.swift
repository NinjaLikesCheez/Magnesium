import SonarrAPI
import SwiftUI

struct ReleaseOptions: Codable, Equatable {
	var sort = "Recommended"
	var source = "All"
	var hideRejected = false
	static func key(_ id: UUID) -> String { "Sonarr.release.\(id)" }
	func visible(_ releases: [Release], text: String) -> [Release] {
		let filtered = releases.filter { item in
			(text.isEmpty || item.title.localizedStandardContains(text))
				&& (source == "All" || item.protocol?.lowercased() == source.lowercased()) && (!hideRejected || !item.flagged)
		}
		switch sort {
		case "Seeders": return filtered.sorted { ($0.seeders ?? -1) > ($1.seeders ?? -1) }
		case "Score": return filtered.sorted { ($0.customFormatScore ?? 0) > ($1.customFormatScore ?? 0) }
		case "Size": return filtered.sorted { ($0.size ?? 0) > ($1.size ?? 0) }
		case "Newest": return filtered.sorted { ($0.age ?? 0) < ($1.age ?? 0) }
		default: return filtered
		}
	}
}

struct InteractiveButton: View {
	let library: Library
	let scope: ReleaseScope
	var body: some View {
		Button(
			scope == .rss ? "Recent RSS Releases" : "Interactive Search",
			systemImage: scope == .rss ? "dot.radiowaves.left.and.right" : "list.magnifyingglass"
		) {
			library.releaseScope = scope
		}
	}
}

struct ReleasesView: View {
	let library: Library
	let scope: ReleaseScope
	@State private var selected: Release?
	@State private var options = ReleaseOptions()
	@State private var text = ""
	@State private var rows: [Release]?
	@State private var problem: Problem?
	@State private var retry = UUID()
	@Environment(\.dismiss) private var dismiss
	var body: some View {
		NavigationStack {
			List {
				if let rows {
					let visible = options.visible(rows, text: text)
					if visible.isEmpty {
						ContentUnavailableView("No matching releases", systemImage: "magnifyingglass")
						Button("Search Again") { retry = UUID() }
						Button("Clear Filters") {
							options = ReleaseOptions(); text = ""
						}
					}
					ForEach(visible) { item in
						NavigationLink {
							ReleaseDetails(item: item) { selected = item }
						} label: {
							ReleaseLabel(item: item)
						}
						#if !os(tvOS)
							.swipeActions(edge: .trailing, allowsFullSwipe: false) {
								Button("Download", systemImage: "arrow.down.circle") { selected = item }.tint(.blue)
							}
						#endif

					}
				} else if let problem {
					ProblemView(problem: problem) { retry = UUID() }
				} else {
					ProgressView("Waiting for indexers"); Button("Restart Search") { retry = UUID() }
				}
			}
			.navigationTitle(scope == .rss ? "Recent Releases" : "Interactive Search")
			.searchable(text: $text, prompt: "Release title")
			.toolbar {
				ToolbarItem(placement: .cancellationAction) {
					Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
				}
				ToolbarItem {
					ActivityFilters(value: $options, baseline: ReleaseOptions()) { draft in
						Picker("Sort", selection: draft.sort) {
							ForEach(["Recommended", "Seeders", "Score", "Size", "Newest"], id: \.self) { Text($0).tag($0) }
						}
						Picker("Protocol", selection: draft.source) {
							ForEach(["All", "Torrent", "Usenet"], id: \.self) { Text($0).tag($0) }
						}.pickerStyle(.segmented)
						Toggle("Hide Rejected", isOn: draft.hideRejected)
					}
				}
			}
			.task(id: retry) {
				let key = ReleaseOptions.key(library.installation)
				let saved = UserDefaults.standard.data(forKey: key)
				options = saved.flatMap { try? JSONDecoder().decode(ReleaseOptions.self, from: $0) } ?? ReleaseOptions()
				problem = nil; rows = nil
				do { let result = try await library.client.releases(scope); if !Task.isCancelled { rows = result } } catch {
					if !Task.isCancelled { problem = Problem(error) }
				}
			}
			.onChange(of: options) { _, value in
				UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: ReleaseOptions.key(library.installation))
			}
		}
		.id(retry)
		.sheet(item: $selected) { item in
			GrabSheet(item: item, library: library, scope: scope) {
				selected = nil; rows = nil; retry = UUID()
			}
		}
	}
}

struct ReleaseLabel: View {
	let item: Release
	var body: some View {
		VStack(alignment: .leading, spacing: 5) {
			Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(3)
			Text(
				[item.quality?.quality?.name, item.protocol?.capitalized, item.indexer].compactMap { $0 }.joined(
					separator: " · ")
			).foregroundStyle(.secondary)
			HStack {
				if let size = item.size { Text(size, format: .byteCount(style: .file)) }
				if let count = item.seeders { Label(String(count), systemImage: "arrow.up") }
				if let score = item.customFormatScore { Text("Score \(score)") }
			}
			if item.flagged {
				Label(item.temporarilyRejected == true ? "Delayed" : "Rejected", systemImage: "exclamationmark.triangle.fill")
					.foregroundStyle(.orange)
			}
		}.font(.caption).padding(.vertical, 4)
	}
}

struct ReleaseDetails: View {
	let item: Release
	let review: () -> Void
	var body: some View {
		List {
			ReleaseLabel(item: item)
			Text(item.title).selectableText()
			if item.flagged {
				SonarrDisclosure("Reasons") {
					ForEach(item.rejections ?? [], id: \.self) { Text($0) }
				}
			}
			Section("Release") {
				if let group = item.releaseGroup { LabeledContent("Group", value: group) }
				if let age = item.age { Text("\(age) days old") }
				if let leechers = item.leechers { Text("\(leechers) leechers") }
				if let flags = item.indexerFlags { Text("Indexer flags: \(flags)") }
				if let series = item.seriesTitle { Text(series) }
				if let season = item.mappedSeasonNumber ?? item.seasonNumber { Text("Season \(season)") }
				if item.fullSeason == true { Text("Season pack") }
				if let numbers = item.mappedEpisodeNumbers ?? item.episodeNumbers {
					LabeledContent("Episodes", value: numbers.map(String.init).joined(separator: ", "))
				}
				if let numbers = item.mappedAbsoluteEpisodeNumbers, !numbers.isEmpty {
					LabeledContent("Absolute", value: numbers.map(String.init).joined(separator: ", "))
				}
				if let languages = item.languages {
					LabeledContent("Languages", value: languages.compactMap(\.name).joined(separator: ", "))
				}
				if let formats = item.customFormats, !formats.isEmpty {
					LabeledContent("Formats", value: formats.compactMap(\.name).joined(separator: ", "))
				}
				if let url = item.info { Link("Indexer Details", destination: url) }
			}
		}.navigationTitle("Release")
			.safeAreaInset(edge: .bottom) {
				Button(action: review) { Label("Review Download", systemImage: "arrow.down.circle").frame(maxWidth: .infinity) }
					.buttonStyle(.borderedProminent).controlSize(.large).padding().sonarrBar()
			}
	}
}
