import CommonArrUI
import CommonUI
import RadarrAPI
import SwiftUI

struct WantedMovies: View {
	@Environment(\.radarrName) private var name
	@Environment(\.scenePhase) private var phase
	@Environment(\.dynamicTypeSize) private var size
	@State private var model: Model
	@State private var request: Request?

	private struct LoadKey: Equatable {
		let filter: Filter
		let revision: UUID
		let files: UUID
	}

	private enum Request: Equatable {
		case page(Int)
		case targets
	}

	init(session: RadarrSession) {
		_model = State(initialValue: Model(session: session))
	}

	var body: some View {
		List {
			if size.isAccessibilitySize {
				sourcePicker
			} else {
				sourcePicker.pickerStyle(.segmented)
			}
			Picker("Monitoring", selection: $model.filter.monitored) {
				Text("Monitored").tag(true)
				Text("Unmonitored").tag(false)
			}
			if let selected = model.selectedSearch {
				SearchAction(search: selected, title: "Search Selected (\(model.selection.count))")
			}
			if let library = model.librarySearch {
				SearchAction(search: library, title: "Search \(library.request.scopeTitle)")
			}
			#if !os(iOS)
				if let problem = model.problem { errorCard(problem) }
			#endif
			if let page = model.failedPage {
				Button { retry(page) } label: {
					Label(model.movies == nil ? "Wanted unavailable. Retry" : "Movies may be outdated. Retry",
						systemImage: "exclamationmark.triangle")
				}
			}
			if model.targetsUnavailable {
				Button("Quality targets unavailable. Retry") { request = .targets }
			}
			if let movies = model.movies {
				if !model.selection.isEmpty {
					Button("Clear selection (\(model.selection.count))") { model.selection.removeAll() }
				}
				rows(movies)
			} else if model.failedPage == nil {
				ProgressView("Loading movies…")
			}
		}
		.navigationTitle("Wanted")
		.toolbar {
			SearchJobsButton(commands: model.session.commands)
			Button("Refresh wanted movies", systemImage: "arrow.clockwise") { retry(1) }.disabled(model.loading)
		}
		.refreshable { await model.load() }
		.radarrUpdates(model.session, .movies, busy: { model.loading }, refresh: { await model.refreshVisible() })
		.onChange(of: model.filter) { request = nil }
		.task(id: phase == .active ? LoadKey(
			filter: model.filter, revision: model.session.commands.refreshID, files: model.edits.fileRevision) : nil) {
			guard phase == .active else { return }
			if model.needsSearchRefresh {
				await model.refreshAfterSearch()
			} else if request == nil {
				await model.refreshVisible()
			}
		}
		.task(id: phase == .active ? request : nil) {
			guard phase == .active, let request else { return }
			switch request {
			case .page(let page): await model.load(page: page)
			case .targets: await model.retryTargets()
			}
			if !Task.isCancelled { self.request = nil }
		}
		.navigationDestination(item: $model.destination) { id in
			if let covers = model.covers {
				MovieDetail(id: id, session: model.session, covers: covers, name: name).id(id)
			}
		}
		#if os(iOS)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
	}

	private var sourcePicker: some View {
		Picker("Wanted list", selection: $model.filter.source) {
			Text("Missing").tag(WantedSource.missing)
			Text("Cutoff Unmet").tag(WantedSource.cutoff)
		}
	}

	@ViewBuilder private func rows(_ movies: [MovieSummary]) -> some View {
		if movies.isEmpty {
			ContentUnavailableView(
				model.filter.source == .missing ? "No missing movies" : "No movies below cutoff",
				systemImage: "film", description: Text("No movies match this monitoring filter."))
		}
		ForEach(movies) { movie in
			HStack(spacing: 8) {
				selectionButton(movie)
				Button { model.destination = movie.id } label: {
					movieLabel(movie)
				}
			}.buttonStyle(.plain)
		}
		if model.loading {
			ProgressView("Updating movies…")
		} else if let page = model.nextPage, model.failedPage == nil {
			Button("Load more movies") { request = .page(page) }
		}
	}

	private func selectionButton(_ movie: MovieSummary) -> some View {
		let selected = model.selection.contains(movie.id)
		return Button { model.toggleSelection(movie.id) } label: {
			Image(systemName: selected ? "checkmark.circle.fill" : "circle")
				.font(.title2)
				.foregroundStyle(selected ? Color.accentColor : Color.secondary)
				.frame(minWidth: 44, minHeight: 44)
				.contentShape(Rectangle())
		}
		.accessibilityLabel(selected ? "Deselect \(movie.displayTitle)" : "Select \(movie.displayTitle)")
		.accessibilityAddTraits(selected ? .isSelected : [])
	}

	private func movieLabel(_ movie: MovieSummary) -> some View {
		ActivityRow(title: movie.displayTitle, subtitle: subtitle(movie)) {
			if let covers = model.covers {
				MoviePoster(movieID: movie.id, revision: movie.posterRevision, covers: covers)
			} else {
				ActivityPlaceholder()
			}
		} content: {
			Text(movie.wantedFile(edits: model.edits))
			if let target = model.target(for: movie) { Text("Target: \(target)") }
		}
	}

	private func subtitle(_ movie: MovieSummary) -> String {
		let monitored = movie.monitored.map { $0 ? "Monitored" : "Unmonitored" } ?? "Monitoring unknown"
		return [movie.releaseYear.map(String.init), movie.wantedAvailability, monitored]
			.compactMap { $0 }.joined(separator: " · ")
	}

	private func retry(_ page: Int) {
		model.problem = nil
		request = .page(page)
	}

	private func errorCard(_ problem: ConnectionForm.Model.Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") { retry(model.failedPage ?? 1) }
	}
}
