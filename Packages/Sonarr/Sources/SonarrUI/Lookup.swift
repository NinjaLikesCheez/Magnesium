import CommonArrUI
import SonarrAPI
import SwiftUI

@MainActor @Observable final class Lookup {
	var term = "" {
		didSet {
			guard term != oldValue else { return }
			token = nil
			rows = []
			message = nil
			busy = !term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		}
	}
	var rows: [LookupHit] = []
	var busy = false
	var message: String?
	private var token: UUID?
	func search(_ client: Client, delay: Duration = .milliseconds(350)) async {
		let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !query.isEmpty else { return }
		let current = UUID()
		token = current
		busy = true
		message = nil

		do {
			try await Task.sleep(for: delay)
			let hits = try await client.lookup(query)
			guard token == current, !Task.isCancelled else { return }
			rows = hits
			busy = false
		} catch {
			guard token == current, !Task.isCancelled, !(error is CancellationError) else { return }
			busy = false
			if case Failure.server(429) = error {
				message = "Too many searches. Wait a moment and retry."
			} else {
				message = Problem(error).subtitle
			}
		}
	}
}

struct LookupSheet: View {
	let library: Library
	let open: (Series) -> Void
	@State private var model = Lookup()
	#if os(iOS)
		@FocusState private var searchFocused: Bool
	#endif
	@State private var retry = UUID()
	@Environment(\.dismiss) private var dismiss
	private struct Request: Equatable { let term: String; let retry: UUID }
	var body: some View {
		NavigationStack {
			VStack(spacing: 0) {
				if model.term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
					ContentUnavailableView(
						"Find a series", systemImage: "tv",
						description: Text("Search by title or enter tvdb: followed by the show’s ID."))
				} else if model.busy {
					ProgressView("Searching Sonarr")
				} else if let message = model.message {
					ContentUnavailableView {
						Label("Search unavailable", systemImage: "exclamationmark.triangle")
					} description: {
						Text(message)
					} actions: {
						Button("Retry") { retry = UUID() }
					}
				} else if model.rows.isEmpty {
					ContentUnavailableView.search(text: model.term)
				} else {
					List(model.rows) { hit in
						if let existing = hit.installed(in: library.shows ?? []) {
							Button {
								open(existing)
							} label: {
								LookupCard(hit: hit, installed: true)
							}.buttonStyle(.plain)
						} else {
							NavigationLink {
								AddSeriesForm(hit: hit, library: library, open: open)
							} label: {
								LookupCard(hit: hit, installed: false)
							}
						}
					}
				}
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity)
			.navigationTitle("Add Series")
			#if os(iOS)
				.navigationBarTitleDisplayMode(.inline)
				.toolbar {
					ToolbarItem(placement: .topBarTrailing) {
						Button("Close", systemImage: "xmark") { dismiss() }
						.labelStyle(.iconOnly)
					}
				}
				// Keep Close available while typing, even when the results view changes.
				.safeAreaInset(edge: .top) {
					HStack {
						Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
						TextField("Title or tvdb:ID", text: $model.term)
						.focused($searchFocused)
						.autocorrectionDisabled()
						.submitLabel(.search)
						.onSubmit { searchFocused = false }
						if !model.term.isEmpty {
							Button("Clear search", systemImage: "xmark.circle.fill") {
								model.term = ""
								searchFocused = true
							}
							.labelStyle(.iconOnly).foregroundStyle(.secondary)
						}
					}
					.padding(.horizontal, 12).frame(minHeight: 44)
					.background(.quaternary, in: Capsule())
					.padding(.horizontal)
				}
			#else
				.searchable(text: $model.term, prompt: "Title or tvdb:ID")
				.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
			#endif
			.task(id: Request(term: model.term, retry: retry)) { await model.search(library.client) }
		}
		#if os(iOS)
			.onAppear { searchFocused = true }
		#endif
	}
}

struct LookupCard: View {
	let hit: LookupHit
	let installed: Bool
	@Environment(\.dynamicTypeSize) private var size
	var body: some View {
		let show = hit.record
		let layout =
			size.isAccessibilitySize
			? AnyLayout(VStackLayout(alignment: .leading))
			: AnyLayout(HStackLayout(alignment: .top, spacing: 14))
		layout {
			// Remote artwork never passes through the authenticated transport.
			PublicArtwork(url: show.poster, maxPixels: 400) { image in
				image.resizable().scaledToFit()
			} placeholder: {
				Color.secondary.opacity(0.1).overlay { Image(systemName: "tv") }
			}.frame(width: 82, height: 123).clipShape(RoundedRectangle(cornerRadius: 9)).accessibilityHidden(true)
			VStack(alignment: .leading, spacing: 5) {
				Text(show.title).font(.headline)
				Text(
					[show.year.map(String.init), show.network, show.status?.capitalized].compactMap { $0 }.joined(
						separator: " · ")
				)
				.foregroundStyle(.secondary)
				if let language = show.originalLanguage?.name { Text(language) }
				if let seasons = show.seasons { Text("\(seasons.filter {$0.seasonNumber > 0}.count) seasons") }
				if installed { Label("In Library", systemImage: "checkmark.circle.fill").foregroundStyle(.tint) }
				if let overview = show.overview { Text(overview).lineLimit(4) }
			}.font(.subheadline)
		}.padding(.vertical, 4).accessibilityElement(children: .combine)
	}
}
