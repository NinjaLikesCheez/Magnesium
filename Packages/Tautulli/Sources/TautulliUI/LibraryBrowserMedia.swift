import CommonUI
import SwiftUI
import TautulliAPI

struct MediaRows: View {
	let context: BrowserContext
	var forcedKind: String?
	var recent = false
	let fetch: @MainActor (Int) async throws -> BrowserPage<LibraryMedia>

	var body: some View {
		BrowserPages(empty: "No media found", fetch: fetch) { model in
			if recent {
				let groups = Dictionary(grouping: model.rows, by: \.groupID)
				ForEach(model.rows) { item in
					if let title = item.groupTitle, let members = groups[item.groupID] {
						if members.first?.id == item.id {
							DisclosureGroup("\(title) (\(members.count))") {
								ForEach(members) { member in MediaLink(context: context, item: member, recent: true) }
							}
						}
					} else {
						MediaLink(context: context, item: item, recent: true)
					}
				}
			} else {
				ForEach(model.rows) { item in MediaLink(context: context, item: item, forcedKind: forcedKind) }
			}
		}
	}
}

struct MediaLink: View {
	let context: BrowserContext
	let item: LibraryMedia
	var forcedKind: String?
	var recent = false
	var inventory = false
	var suspected = false
	@State private var image: CGImage?

	var body: some View {
		let kind = forcedKind ?? item.kind
		NavigationLink {
			LibraryMediaDetail(context: context, item: item, kind: kind)
		} label: {
			HStack(alignment: .top, spacing: 12) {
				Group {
					if let image {
						Image(decorative: image, scale: 1).resizable().scaledToFit()
					} else {
						Image(systemName: "photo").foregroundStyle(.secondary)
					}
				}.frame(width: 40, height: 60).accessibilityHidden(true)
				VStack(alignment: .leading, spacing: 4) {
					Text(item.title).font(.headline)
					Text([kind.capitalized, item.year, item.edition, "#" + item.id].compactMap { $0 }.joined(separator: " · "))
						.foregroundStyle(.secondary)
					if recent, let date = item.added { Text(date, style: .date) }
					if inventory {
						Text("\(fileSize(item.bytes)) · \(item.format ?? "Format unknown")")
						if let date = item.lastPlay {
							Text("Last recorded play: \(date.formatted(date: .abbreviated, time: .omitted))")
						} else {
							Text(item.plays == 0 ? "No recorded plays" : "Last play unknown")
						}
						if suspected { Label("Possible duplicate", systemImage: "square.on.square") }
					}
				}.font(.subheadline)
			}
		}
		.task(id: item.id) {
			let result = try? await context.artwork?.thumbnail(item.id)
			if !Task.isCancelled { image = result }
		}
		.onDisappear { image = nil }
	}
}

private struct LibraryMediaDetail: View {
	let context: BrowserContext
	let item: LibraryMedia
	let kind: String

	var body: some View {
		List {
			Section {
				Text(item.title).font(.headline)
				if !["collection", "playlist"].contains(kind) {
					MediaDestinations(client: context.client, key: item.id)
					BrowserRead {
						try await context.client.browserMetadata(item.id)
					} content: { detail in
						if let year = detail.year { LabeledContent("Year", value: year) }
						if let edition = detail.edition { LabeledContent("Edition", value: edition) }
						ForEach(Array(detail.versions.enumerated()), id: \.offset) { index, version in
							LabeledContent("Version \(index + 1)", value: version)
						}
					}
				}
				BrowserStatsLink(client: context.client, key: item.id, kind: kind)
				if !["collection", "playlist"].contains(kind) {
					NavigationLink("Recorded Plays") {
						LibraryPlays(client: context.client, key: item.id, kind: kind)
					}
				}
			}
			if ["artist", "album", "show", "season", "collection", "playlist"].contains(kind) {
				Section("Contents") {
					MediaRows(context: context) { _ in try await context.client.browserChildren(item.id, kind: kind) }
				}
			}
		}.navigationTitle(kind.capitalized).privacySensitive()
	}
}

private struct LibraryPlays: View {
	let client: TautulliClient
	@State private var model: HistoryView.Model

	init(client: TautulliClient, key: String, kind: String) {
		self.client = client
		_model = State(initialValue: HistoryView.Model(query: HistoryQuery(ratingKey: key, kind: kind)))
	}

	var body: some View {
		List {
			ForEach(model.rows) { play in
				NavigationLink {
					PlayDetail(client: client, play: play, stream: nil)
				} label: {
					VStack(alignment: .leading) {
						Text(play.viewer)
						if let date = play.date { Text(date.formatted()).foregroundStyle(.secondary) }
					}
				}
			}
			if model.loading {
				ProgressView("Loading plays")
			} else if model.hasMore {
				Button("Load More") { model.next() }
			} else if model.rows.isEmpty {
				Text("No recorded plays")
			}
		}
		.navigationTitle("Recorded Plays")
		.task(id: model.requestID) { [token = model.requestID] in
			await model.load(token) { try await client.history($0, start: $1) }
		}
		.panel(item: $model.problem) { problem in
			ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") { model.next() }
		}
	}
}
