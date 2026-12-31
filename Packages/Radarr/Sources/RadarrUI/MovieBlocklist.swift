import CommonUI
import RadarrAPI
import SwiftUI

struct MovieBlocklist: View {
	@Environment(\.scenePhase) private var phase
	@Environment(\.radarrInstallationName) private var name
	@State private var model: Model
	@State private var pending: Review?
	@State private var retry = UUID()

	init(session: RadarrSession, movieID: Int? = nil) {
		_model = State(initialValue: Model(session: session, movieID: movieID))
	}

	var body: some View {
		List {
			#if !os(iOS)
				if let problem = model.problem { errorCard(problem) }
			#endif
			status
			if let items = model.items {
				if items.isEmpty {
					ContentUnavailableView("No blocked releases", systemImage: "nosign")
				} else {
					actions
					let visible = model.visible
					if visible.isEmpty { ContentUnavailableView.search(text: model.filter) }
					ForEach(visible) { release in row(release) }
				}
			}
		}
		.navigationTitle(model.movieID == nil ? "Blocklist" : "Movie blocklist")
		.searchable(text: $model.filter, prompt: "Filter releases")
		.toolbar {
			Button("Refresh blocklist", systemImage: "arrow.clockwise") { retry = UUID() }.disabled(model.busy)
		}
		.refreshable { await model.load() }
		.task(id: phase == .active ? retry : nil) {
			if phase == .active && pending == nil { await model.load() }
		}
		.sheet(item: $pending) { review in
			NavigationStack {
				List {
					Section(name) {
						if model.stale { Text("Blocklist changed. Cancel and refresh before reviewing again.") }
						Text(review.explanation)
						Text("Radarr may grab these releases again in the future. This won’t start a search or delete files.")
					}
					Section("Releases (\(review.rows.count))") {
						ForEach(review.rows) { release in details(release) }
					}
					Button(review.action, role: .destructive) {
						pending = nil
						Task { await model.confirm(review) }
					}.disabled(model.review(review.scope) != review)
				}
				.navigationTitle("Review removal")
				.toolbar { Button("Cancel", role: .cancel) { pending = nil } }
			}
		}
		#if os(iOS)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
	}

	private func errorCard(_ problem: ConnectionForm.Model.Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: "Refresh blocklist") {
			model.problem = nil
			retry = UUID()
		}
	}

	@ViewBuilder private var status: some View {
		if model.busy {
			ProgressView("Updating blocklist…")
		} else if model.stale {
			Button(model.items == nil ? "Blocklist unavailable. Retry" : "Blocklist may be outdated. Retry") {
				retry = UUID()
			}
		}
		if model.changed {
			Text("The blocklist changed. No removal was sent. Review the current entries.")
		}
		if model.uncertain { Text("Radarr didn’t confirm the request. It won’t be sent again automatically.") }
		if model.requestedCount > 0 && !model.busy {
			if let remaining = model.remaining, !model.stale {
				Text("Still blocked: \(remaining.count) of \(model.requestedCount) reviewed releases.")
			} else {
				Text("Removal not verified. Refresh to check the blocklist.")
			}
		}
	}

	private var actions: some View {
		Section {
			Button("Remove selected (\(model.selection.count))…") { pending = model.review(.selected) }
				.disabled(model.selection.isEmpty)
			if model.movieID == nil {
				Button("Clear entire blocklist…", role: .destructive) { pending = model.review(.all) }
			}
		}.disabled(model.busy || model.stale)
	}

	private func row(_ release: BlockedRelease) -> some View {
		Section {
			Button { model.toggle(release.id) } label: {
				HStack(alignment: .top) {
					Image(systemName: model.selection.contains(release.id) ? "checkmark.circle.fill" : "circle")
						.accessibilityHidden(true)
					details(release)
				}
			}
			.buttonStyle(.plain)
			.accessibilityValue(model.selection.contains(release.id) ? "Selected" : "Not selected")
			.accessibilityHint("Toggle selection for removal")
			.disabled(model.busy || model.stale)
			if model.movieID == nil, let id = release.linkedMovieID, let covers = model.session.covers {
				NavigationLink {
					MovieDetail(id: id, session: model.session, covers: covers, name: name)
				} label: {
					Label(release.movie?.title ?? "View movie", systemImage: "film").privacySensitive()
				}
			}
			Button("Remove from blocklist…") { pending = model.review(.one(release.id)) }
				.accessibilityHint(Text(release.heading))
				.disabled(model.busy || model.stale)
		}
	}

	private func details(_ release: BlockedRelease) -> some View {
		VStack(alignment: .leading, spacing: 5) {
			Text(release.heading).font(.headline)
			Text(release.message ?? "No reason provided")
			Text([release.indexer ?? "Unknown indexer", release.protocol, release.timestamp]
				.compactMap { $0 }.joined(separator: " · "))
				.font(.subheadline).foregroundStyle(.secondary)
			if model.remaining?.contains(release.id) == true && !model.stale {
				Label("Still blocked", systemImage: "exclamationmark.triangle")
			}
		}.accessibilityElement(children: .combine).privacySensitive()
	}
}

extension MovieBlocklist.Review {
	var action: String {
		switch scope {
		case .one: "Remove release"
		case .selected: "Remove selected releases"
		case .all: "Clear entire blocklist"
		}
	}

	var explanation: String {
		switch scope {
		case .one: "Remove only this release from the blocklist."
		case .selected: "Remove only the selected entries listed below. Other entries stay blocked."
		case .all: "Remove every entry for all movies on this server, including releases hidden by filters."
		}
	}
}
