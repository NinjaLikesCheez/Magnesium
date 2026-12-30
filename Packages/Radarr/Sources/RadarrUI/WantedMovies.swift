import CommonArrUI
import CommonUI
import RadarrAPI
import SwiftUI

struct WantedMovies: View {
	@Environment(\.scenePhase) private var phase
	@Environment(\.dynamicTypeSize) private var size
	@State private var model: Model
	@State private var requestedPage: Int?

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
			#if !os(iOS)
				if let problem = model.problem { errorCard(problem) }
			#endif
			if let page = model.failedPage {
				Button { retry(page) } label: {
					Label(model.movies == nil ? "Wanted unavailable. Retry" : "Movies may be outdated. Retry",
						systemImage: "exclamationmark.triangle")
				}
			} else if model.targetsUnavailable {
				Button("Quality targets unavailable. Retry") { retry(1) }
			}
			if let movies = model.movies {
				rows(movies)
			} else if model.failedPage == nil {
				ProgressView("Loading movies…")
			}
		}
		.navigationTitle("Wanted")
		.toolbar {
			Button("Refresh wanted movies", systemImage: "arrow.clockwise") { retry(1) }.disabled(model.loading)
		}
		.refreshable { await model.load() }
		.onChange(of: model.filter) { requestedPage = nil }
		.task(id: phase == .active ? model.filter : nil) {
			guard phase == .active, model.movies == nil, model.failedPage == nil else { return }
			await model.load()
		}
		.task(id: phase == .active ? requestedPage : nil) {
			guard phase == .active, let requestedPage else { return }
			await model.load(page: requestedPage)
			if !Task.isCancelled { self.requestedPage = nil }
		}
		.navigationDestination(item: $model.destination) { id in
			if let covers = model.covers { MovieDetail(id: id, session: model.session, covers: covers).id(id) }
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
			Button { model.destination = movie.id } label: {
				ActivityRow(title: movie.displayTitle, subtitle: subtitle(movie)) {
					if let covers = model.covers {
						MoviePoster(movieID: movie.id, revision: movie.posterRevision, covers: covers)
					} else {
						ActivityPlaceholder()
					}
				} content: {
					Text(movie.wantedFile)
					if let target = model.target(for: movie) { Text("Target: \(target)") }
				}
			}.buttonStyle(.plain)
		}
		if model.loading {
			ProgressView("Updating movies…")
		} else if let page = model.nextPage, model.failedPage == nil {
			Button("Load more movies") { requestedPage = page }
		}
	}

	private func subtitle(_ movie: MovieSummary) -> String {
		let monitored = movie.monitored.map { $0 ? "Monitored" : "Unmonitored" } ?? "Monitoring unknown"
		return [movie.releaseYear.map(String.init), movie.wantedAvailability, monitored]
			.compactMap { $0 }.joined(separator: " · ")
	}

	private func retry(_ page: Int) {
		model.problem = nil
		requestedPage = page
	}

	private func errorCard(_ problem: ConnectionForm.Model.Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") { retry(model.failedPage ?? 1) }
	}
}
