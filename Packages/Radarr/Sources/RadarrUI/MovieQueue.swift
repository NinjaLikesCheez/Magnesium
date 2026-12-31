import CommonArrUI
import CommonUI
import RadarrAPI
import SwiftUI

struct MovieQueue: View {
	@Environment(\.scenePhase) private var phase
	@State private var model: Model
	@State private var requestedPage: Int?
	// The sheet can be open before a write starts. Observe it independently of the queue's write lock.
	@MainActor @Observable final class Presentation {
		var review: QueueReview?

		// Dismissing an unsubmitted review must also wake a deferred command refresh.
		func refreshID(for model: Model) -> UUID? {
			review == nil ? model.session.commands.refreshID : nil
		}
	}
	@State private var presentation = Presentation()
	private var busy: Bool { presentation.review != nil || model.reviewing || model.loading }
	let name: String

	init(session: RadarrSession, name: String) {
		self.name = name
		_model = State(initialValue: Model(session: session))
	}

	var body: some View {
		List {
			NavigationLink {
				ImportFolders(session: model.session, name: name)
			} label: {
				Label("Inspect a Folder", systemImage: "folder")
			}
			ForEach(model.session.commands.scans) { job in
				ScanStatus(job: job, commands: model.session.commands)
			}
			ForEach(model.session.commands.uncertainRemovals) { removal in
				Section("Queue action unconfirmed") {
					ForEach(removal.rows) { row in Text(verbatim: row.heading).privacySensitive() }
					Text("Check Radarr and the download client before allowing more changes. Dismissal won’t cancel the action.")
					Button("Dismiss and Allow Changes", role: .destructive) {
						model.session.commands.acknowledge(removal)
					}
				}
			}
			#if !os(iOS)
				if let problem = model.problem { errorCard(problem) }
			#endif
			if let page = model.failedPage {
				Button {
					retry(page)
				} label: {
					Label(model.items == nil ? "Queue unavailable. Retry" : "Queue may be outdated. Retry",
						systemImage: "exclamationmark.triangle")
				}
			}
			if let items = model.items {
				rows(items)
			} else if model.failedPage == nil {
				ProgressView("Loading queue…")
			}
		}
		.navigationTitle("Queue")
		.sheet(item: $presentation.review) { review in
			QueueActionSheet(review: review, name: name)
		}
		.toolbar {
			SearchJobsButton(commands: model.session.commands)
			Button("Queue actions", systemImage: "checklist") {
				presentation.review = QueueReview(queue: model, rows: visible)
			}
			.disabled(model.loading || visible.isEmpty)
			Button("Refresh queue", systemImage: "arrow.clockwise") { retry(1) }.disabled(model.loading)
			ActivityFilters(value: $model.options, baseline: Options()) { draft in
				Picker("Show", selection: draft.filter) {
					Text("All downloads").tag(Options.Filter.all)
					Text("Needs attention").tag(Options.Filter.attention)
					Text("Delayed").tag(Options.Filter.delayed)
					Text("Unmatched").tag(Options.Filter.unmatched)
				}
				Picker("Sort loaded downloads", selection: draft.byTitle) {
					Text("Time left").tag(false)
					Text("Title").tag(true)
				}
				ActivitySortDirection(ascending: draft.ascending)
			}
		}
		.refreshable { await model.load() }
		.radarrUpdates(model.session, .queue, busy: { busy }, refresh: {
			if model.selected == nil { await model.refreshVisible() }
		})
		.task(id: phase == .active ? presentation.refreshID(for: model) : nil) {
			guard phase == .active, presentation.review == nil else { return }
			if model.needsSearchRefresh {
				await model.refreshAfterSearch()
			} else if requestedPage == nil, model.selected == nil {
				await model.refreshVisible()
			}
		}
		.task(id: phase == .active ? requestedPage : nil) {
			guard phase == .active, let requestedPage else { return }
			await model.load(page: requestedPage)
			if !Task.isCancelled { self.requestedPage = nil }
		}
		.navigationDestination(item: $model.selected) { id in
			if let row = model.selectedItem, row.id == id {
				QueueInspection(item: row, session: model.session, covers: model.covers) {
					presentation.review = QueueReview(queue: model, rows: [row])
				}
				.radarrUpdates(model.session, .queue, busy: { busy }, refresh: { await model.refreshVisible() })
				.task(id: phase == .active) {
					if phase == .active, presentation.review == nil { await model.refreshVisible() }
				}
			} else {
				ContentUnavailableView(QueueReview.Result.absent.rawValue, systemImage: "tray")
			}
		}
		#if os(iOS)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
	}

	private var visible: [QueueItem] { model.options.visible(model.items ?? []) }

	@ViewBuilder private func rows(_ items: [QueueItem]) -> some View {
		let visible = self.visible
		if items.isEmpty {
			ContentUnavailableView("Queue is empty", systemImage: "tray")
		} else if visible.isEmpty {
			ContentUnavailableView("No matches in loaded downloads", systemImage: "line.3.horizontal.decrease.circle")
			Button("Clear filters") { model.options = Options() }
		}
		ForEach(visible) { item in
			Button { model.selected = item.id } label: {
				ActivityRow(title: item.heading, subtitle: item.facts.isEmpty ? nil : item.facts.joined(separator: " · ")) {
					QueuePoster(item: item, covers: model.covers)
				} content: {
					QueueStatusView(item: item)
					if let message = item.messages.first { Text(message).lineLimit(2) }
				}
			}.buttonStyle(.plain)
		}
		if model.loading {
			ProgressView("Updating queue…")
		} else if let page = model.nextPage, model.failedPage == nil {
			Button("Load more downloads") { requestedPage = page }
		}
	}

	private func retry(_ page: Int) {
		model.problem = nil
		requestedPage = page
	}

	private func errorCard(_ problem: ConnectionForm.Model.Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") { retry(model.failedPage ?? 1) }
	}
}

private struct QueuePoster: View {
	let item: QueueItem
	let covers: MovieCovers?
	var body: some View {
		if let id = item.matchedID, let covers {
			MoviePoster(movieID: id, revision: item.movie?.posterRevision, covers: covers)
		} else {
			ActivityPlaceholder()
		}
	}
}

private struct QueueStatusView: View {
	let item: QueueItem
	var body: some View {
		if item.needsAttention {
			Label("\(item.stateLabel) · Needs attention", systemImage: "exclamationmark.triangle.fill")
		} else {
			Text(item.stateLabel)
		}
		if let progress = item.progress {
			ProgressView(value: progress).progressViewStyle(.linear).accessibilityLabel("Downloaded")
			Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit().accessibilityHidden(true)
		}
		if let eta = item.eta { Text("ETA: \(eta)").foregroundStyle(.secondary) }
	}
}

private struct QueueInspection: View {
	@Environment(\.radarrName) private var name
	let item: QueueItem
	let session: RadarrSession
	let covers: MovieCovers?
	let review: () -> Void
	@State private var artwork: CGImage?
	@Environment(\.scenePhase) private var phase

	var body: some View {
		List {
			ActivityHeader(title: item.heading, facts: item.facts) {
				if let artwork { Image(decorative: artwork, scale: 1).resizable().scaledToFill() }
			} poster: {
				QueuePoster(item: item, covers: covers)
			}
			Section("Status") { QueueStatusView(item: item) }
			if item.downloadId?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
				NavigationLink("Inspect Import Candidates") {
					ImportInspection(session: session, source: .download(item), name: name)
				}
			}
			Button("Queue actions", systemImage: "checklist", action: review)
			if !item.messages.isEmpty {
				Section("Needs attention") {
					ForEach(item.messages.indices, id: \.self) { Text(item.messages[$0]) }
				}
			}
			if let id = item.matchedID, let covers {
				NavigationLink("View movie") {
					MovieDetail(id: id, session: session, covers: covers, name: name).id(id)
				}
			}
			Section("Release") {
				if let title = item.title, !title.isEmpty { Text(title) }
				if let indexer = item.indexer { LabeledContent("Indexer", value: indexer) }
				if let total = item.bytes.total {
					LabeledContent("Size", value: total.formatted(.byteCount(style: .file)))
				}
				if item.matchedID == nil { Text("No matching movie in the library.") }
			}
		}
		.navigationTitle("Download")
		#if os(iOS)
			.navigationBarTitleDisplayMode(.inline)
		#endif
		.task(id: phase == .active ? item.matchedID : nil) {
			guard phase == .active, let id = item.matchedID, let covers else { return }
			let cover = MovieCover(movieID: id, kind: .fanart, revision: item.movie?.fanartRevision)
			let image = try? await covers.image(cover)
			if !Task.isCancelled { artwork = image }
		}
	}
}
