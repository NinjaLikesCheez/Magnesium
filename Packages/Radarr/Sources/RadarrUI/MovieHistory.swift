import CommonArrUI
import CommonUI
import RadarrAPI
import SwiftUI

struct MovieHistory: View {
	@Environment(\.scenePhase) private var phase
	@State private var model: Model
	@State private var requestedPage: Int?

	init(session: RadarrSession, movieID: Int? = nil) {
		_model = State(initialValue: Model(session: session, movieID: movieID))
	}

	var body: some View {
		List {
			#if !os(iOS)
				if let problem = model.problem { errorCard(problem) }
			#endif
			ForEach(model.unresolvedFailures) { event in
				Section("Failure not confirmed") {
					Text(event.source ?? event.heading).privacySensitive()
					Text(event.timestamp)
					Text("Check history and queue before allowing another failure report for this download.")
					Button("I’ve checked — allow new actions") { model.acknowledge(event) }
				}
			}
			if let page = model.failedPage {
				Button(model.items == nil ? "History unavailable. Retry" : "History may be outdated. Retry") {
					requestedPage = page
				}
			}
			if let items = model.items {
				if items.isEmpty {
					ContentUnavailableView("No history yet", systemImage: "clock.arrow.circlepath")
				}
				ForEach(items) { event in
					Button { model.selected = event.id } label: { row(event) }.buttonStyle(.plain)
				}
				if model.loading {
					ProgressView("Updating history…")
				} else if let page = model.nextPage, model.failedPage == nil {
					Button("Load older events") { requestedPage = page }
				}
			} else if model.failedPage == nil {
				ProgressView("Loading history…")
			}
		}
		.navigationTitle(model.movieID == nil ? "History" : "Movie history")
		.toolbar {
			if model.movieID == nil {
				NavigationLink {
					MovieBlocklist(session: model.session)
				} label: {
					Label("Blocklist", systemImage: "nosign")
				}
			}
			Button("Refresh history", systemImage: "arrow.clockwise") { requestedPage = 1 }.disabled(model.loading)
		}
		.refreshable { await model.load() }
		.radarrUpdates(model.session, .history, busy: { model.loading }, refresh: {
			if model.selected == nil { await model.refreshVisible() }
		})
		.task(id: phase == .active ? model.session.historyChanges.revision : nil) {
			guard phase == .active, !model.loadingCurrentRevision, model.stale || requestedPage == nil else { return }
			await model.refreshVisible()
		}
		.task(id: phase == .active ? requestedPage : nil) {
			guard phase == .active, let requestedPage else { return }
			await model.load(page: requestedPage)
			if !Task.isCancelled { self.requestedPage = nil }
		}
		.navigationDestination(item: $model.selected) { id in
			if let event = model.snapshot, event.id == id {
				HistoryInspection(model: model, event: event)
					.radarrUpdates(model.session, .history, busy: {
						model.loading || model.outcome(id) == .sending
					}, refresh: { await model.refreshVisible() })
			}
		}
		#if os(iOS)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
	}

	private func errorCard(_ problem: ConnectionForm.Model.Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: "Refresh history") {
			model.problem = nil
			requestedPage = model.failedPage ?? 1
		}
	}

	private func row(_ event: HistoryEvent) -> some View {
		ActivityRow(title: event.heading, subtitle: event.quality?.quality?.name) {
			if let movie = event.matchedMovie, let covers = model.session.covers {
				MoviePoster(movieID: movie.id, revision: movie.posterRevision, covers: covers)
			} else {
				ActivityPlaceholder()
			}
		} content: {
			Text(event.label).fontWeight(.semibold)
			Text(event.timestamp).foregroundStyle(.secondary)
			if event.matchedMovie == nil { Text("Not linked to a movie") }
			if model.outcome(event.id) == .uncertain { Text("Failure not confirmed") }
		}.privacySensitive()
	}
}

private struct HistoryInspection: View {
	@Environment(\.radarrInstallationName) private var name
	@Bindable var model: MovieHistory.Model
	let event: HistoryEvent
	@State private var confirming = false

	var body: some View {
		List {
			Section {
				Text(event.heading).font(.headline)
				Text(event.timestamp).foregroundStyle(.secondary)
				if let source = event.source, source != event.heading { Text(source) }
				if let quality = event.quality?.quality?.name { LabeledContent("Quality", value: quality) }
				if !model.snapshotIsListed {
					Text("Showing saved details. This event isn’t in the currently loaded history.")
				} else if model.movieID == nil, let movie = event.matchedMovie {
					NavigationLink("Movie history") { MovieHistory(session: model.session, movieID: movie.id) }
				} else if event.matchedMovie == nil {
					Text("No matching movie in the library.")
				}
			}.privacySensitive()
			if let problem = model.problem {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Dismiss") { model.problem = nil }
			}
			if model.stale { Text("History may be outdated. Pull to refresh.") }
			failureAction
			let related = model.related(to: event.id)
			if !related.isEmpty {
				Section("Same download in loaded history") {
					ForEach(related) { item in
						VStack(alignment: .leading) {
							Text(item.label)
							Text(item.timestamp).font(.subheadline).foregroundStyle(.secondary)
						}.accessibilityElement(children: .combine)
					}
				}
			}
		}
		.navigationTitle(event.label)
		.refreshable { await model.load() }
	}

	@ViewBuilder private var failureAction: some View {
		switch model.outcome(event.id) {
		case .sending: ProgressView("Marking download failed…")
		case .accepted: Label("Radarr accepted the failure report", systemImage: "checkmark.circle")
		case .uncertain:
			Label("Failure not confirmed. Check history and queue before taking further action.",
				systemImage: "exclamationmark.triangle")
		case nil:
			if model.canMark(event.id) {
				Button("Mark download failed…", role: .destructive) { confirming = true }
					.confirmationDialog("Mark download failed on \(name)?", isPresented: $confirming, titleVisibility: .visible) {
						Button("Mark download failed", role: .destructive) {
							Task { await model.markFailed(event) }
						}
						Button("Cancel", role: .cancel) {}
					} message: {
						Text("""
							\(event.source ?? event.heading) · \(event.timestamp)
							Radarr will record a failure and blocklist this release. It may automatically search for and \
							download a replacement. This is not a request to remove the download from the client.
							""")
					}
			}
		}
	}
}
