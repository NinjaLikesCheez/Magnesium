import RadarrAPI
import SwiftUI

extension EnvironmentValues {
	@Entry var radarrName = "Radarr"
}

/// Bind the preview to the original connection, never the session's replacement tracker.
@MainActor struct AutomaticSearch: Identifiable {
	let id = UUID()
	let request: CommandRequest
	let commands: CommandJobs
	let movies: [String]

	init?(_ scope: WantedMovies.SearchScope, commands: CommandJobs, movies: [MovieSummary] = []) {
		self.commands = commands
		switch scope {
		case .movies(let ids):
			guard !ids.isEmpty, ids.allSatisfy({ $0 > 0 && Int32(exactly: $0) != nil }) else { return nil }
			let selected = Set(ids)
			request = .moviesSearch(selected)
			let summaries = Dictionary(grouping: movies, by: \.id)
			self.movies = selected.sorted().map { id in
				let identifier = "Movie #\(id)"
				guard let movie = summaries[id]?.first else { return identifier }
				let year = movie.releaseYear.map { " (\($0))" } ?? ""
				return "\(movie.displayTitle)\(year) · \(identifier)"
			}
		case .entireList(let source):
			request = source == .missing ? .missingMoviesSearch : .cutoffUnmetMoviesSearch
			self.movies = []
		}
	}

	var explanation: String {
		switch request {
		case .refreshCollections: "Refresh all collections."
		case .resetQualityDefinitions: "Reset all quality sizes."
		case .refreshMovie, .rescanMovie, .renameFile: request.scopeTitle
		case .downloadedMoviesScan: "Scan for imports."
		case .manualImport: "Import only reviewed files."
		case .moviesSearch:
			"Only these movies will be searched, even if unmonitored or not yet available."
		case .missingMoviesSearch, .cutoffUnmetMoviesSearch:
			"Radarr searches monitored movies across the entire library, excluding queued movies. "
			+ "Your selection, loaded pages and monitoring filter do not limit this search."
		}
	}

	func confirm() async { await commands.submit(request, movies: movies) }
}

extension CommandRequest {
	var scopeTitle: String {
		switch self {
		case .moviesSearch(let ids): ids.count == 1 ? "1 movie" : "\(ids.count) movies"
		case .refreshCollections: "All collections"
		case .resetQualityDefinitions: "All quality sizes"
		case .refreshMovie: "Refresh Metadata"
		case .rescanMovie: "Rescan Disk"
		case .renameFile: "Rename File"
		case .downloadedMoviesScan: "Import scan"
		case .manualImport: "Manual import"
		case .missingMoviesSearch: "Missing · Entire library"
		case .cutoffUnmetMoviesSearch: "Cutoff Unmet · Entire library"
		}
	}
}

struct SearchAction: View {
	@Environment(\.radarrName) private var name
	@State private var preview: AutomaticSearch?
	let search: AutomaticSearch
	let title: String

	var body: some View {
		if let job = search.commands.jobs[search.request] {
			SearchJobsButton(commands: search.commands, label: "\(title) · \(job.statusText)")
		} else {
			Button(title, systemImage: "magnifyingglass") { preview = search }
				.sheet(item: $preview) { snapshot in
					NavigationStack {
						List {
							Section {
								Text(name).font(.headline).privacySensitive()
								Text(snapshot.request.scopeTitle)
								Text(snapshot.explanation)
								Text("Radarr may start downloads automatically. A search may also find no suitable release.")
							}
							ForEach(snapshot.movies.indices, id: \.self) { index in
								Text(snapshot.movies[index]).privacySensitive()
							}
						}
						.navigationTitle("Automatic Search")
						.toolbar {
							ToolbarItem(placement: .cancellationAction) { Button("Cancel") { preview = nil } }
							ToolbarItem(placement: .confirmationAction) {
								Button("Search") {
									preview = nil
									Task { await snapshot.confirm() }
								}.disabled(snapshot.commands.jobs[snapshot.request] != nil)
							}
						}
					}
				}
		}
	}
}
