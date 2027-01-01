import CommonUI
import SwiftUI
import TautulliAPI

/// Mount under the session generation so a connection change discards the navigation tree and artwork cache.
struct LibraryBrowserView: View {
	let client: TautulliClient
	@State private var artwork: LibraryArtwork?
	@State private var search = ""

	init(client: TautulliClient, connection: Connection? = nil) {
		self.client = client
		_artwork = State(initialValue: connection.map { LibraryArtwork(connection: $0) })
	}

	var body: some View {
		let context = BrowserContext(client: client, artwork: artwork)
		let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
		List {
			if query.isEmpty {
				BrowserPages(empty: "No libraries") {
					try await client.browserLibraries(start: $0)
				} content: { model in
					ForEach(model.rows) { library in
						NavigationLink {
							LibrarySectionView(context: context, library: library)
						} label: {
							VStack(alignment: .leading, spacing: 5) {
								Text(library.title).font(.headline)
								Text(library.counts).font(.subheadline).foregroundStyle(.secondary)
								if library.archived { Label("Archived", systemImage: "archivebox").font(.caption) }
							}
						}
					}
				}
			} else {
				Section {
					MediaRows(context: context) { _ in
						try await Task.sleep(for: .milliseconds(300))
						return try await client.browserSearch(query)
					}.id(query)
				} footer: {
					Text("Up to 25 matches per media type. Refine your search to narrow results.")
				}
			}
		}
		.navigationTitle("Libraries")
		.searchable(text: $search, prompt: "Search media on server")
		.privacySensitive()
	}
}

struct BrowserContext {
	let client: TautulliClient
	let artwork: LibraryArtwork?
}

extension LibraryBrowserView {
	@Observable @MainActor
	final class Model<Row: Decodable & Identifiable & Sendable> where Row.ID == String {
		private(set) var rows: [Row] = []
		private(set) var offset = 0
		private(set) var total: Int?
		private(set) var bytes: Int?
		private(set) var scanned: Date?
		private(set) var unavailable = 0
		private(set) var loading = false
		private(set) var hasMore = true
		var problem: Problem?

		func load(_ fetch: @MainActor (Int) async throws -> BrowserPage<Row>) async {
			guard !loading, hasMore, !Task.isCancelled else { return }
			loading = true
			problem = nil
			defer { loading = false }
			do {
				let page = try await fetch(offset)
				guard !Task.isCancelled else { return }
				let count = page.rows.count + page.unavailable
				var seen = Set(rows.map(\.id))
				let added = page.rows.filter { seen.insert($0.id).inserted }
				if page.paged && added.isEmpty && page.unavailable == 0 && (page.total ?? offset) > offset {
					throw TautulliError.malformed
				}
				rows += added
				offset += count
				unavailable += page.unavailable
				total = page.total
				bytes = page.bytes
				scanned = page.scanned
				hasMore = page.paged && count > 0 && (total.map { offset < $0 } ?? (count >= 25 && !added.isEmpty))
			} catch {
				if !Task.isCancelled { problem = Problem(error) }
			}
		}
	}
}

struct BrowserPages<Row: Decodable & Identifiable & Sendable, Content: View>: View where Row.ID == String {
	let empty: String
	let fetch: @MainActor (Int) async throws -> BrowserPage<Row>
	@ViewBuilder let content: (LibraryBrowserView.Model<Row>) -> Content
	@State private var model = LibraryBrowserView.Model<Row>()
	@State private var request = UUID()
	@State private var finished: UUID?

	var body: some View {
		Group {
			content(model)
			if model.unavailable > 0 { Text("Unavailable items: \(model.unavailable)").foregroundStyle(.secondary) }
			if finished != request {
				ProgressView("Loading").task(id: request) { [token = request] in
					await model.load(fetch)
					if !Task.isCancelled { finished = token }
				}
			} else if let problem = model.problem {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") { request = UUID() }
			} else if model.hasMore {
				Button("Load More") { request = UUID() }
			} else if model.rows.isEmpty && model.unavailable == 0 {
				Text(empty).foregroundStyle(.secondary)
			}
		}
	}
}

private extension BrowserLibrary {
	var counts: String {
		var parts = [kind.capitalized]
		if let count { parts.append("Items: \(count)") }
		if let parents { parts.append((kind == "artist" ? "Albums: " : "Seasons: ") + String(parents)) }
		if let children { parts.append((kind == "artist" ? "Tracks: " : "Episodes: ") + String(children)) }
		return parts.joined(separator: " · ")
	}
}

private struct LibrarySectionView: View {
	let context: BrowserContext
	let library: BrowserLibrary

	var body: some View {
		List {
			Section {
				Text(library.counts)
				if library.archived { Label("Archived", systemImage: "archivebox") }
				if let seconds = library.seconds { LabeledContent("Watch time", value: watchTime(seconds)) }
				BrowserRead {
					try await context.client.browserViewers(section: library.id)
				} content: { count in
					LabeledContent("Active viewers", value: count.formatted())
				}
				BrowserStatsLink(client: context.client, key: library.id, kind: nil)
			}
			Section {
				NavigationLink("Media Inventory") { LibraryInventory(context: context, library: library) }
				ForEach(["Collection", "Playlist"], id: \.self) { kind in
					NavigationLink(kind + "s") {
						List {
							MediaRows(context: context, forcedKind: kind.lowercased()) { start in
								try await context.client.browserLists(section: library.id, playlists: kind == "Playlist", start: start)
							}
						}.navigationTitle(kind + "s")
					}
				}
			}
			Section("Recently added") {
				MediaRows(context: context, recent: true) {
					try await context.client.browserRecent(section: library.id, start: $0)
				}
			}
		}.navigationTitle(library.title)
	}
}
