import CommonUI
import MagnesiumModule
import RadarrAPI
import SwiftUI

extension RadarrModule {
	func mediaDestination(for reference: MediaReference, name: String) -> AnyView? {
		guard case .movie(let tmdb) = reference, tmdb > 0 else { return nil }
		return AnyView(
			LinkedMovie(session: session, generation: session.generation, name: name, tmdb: tmdb)
				.environment(\.radarrInstallationName, name)
				.modifier(CommandObservation(commands: session.commands))
				.radarrUpdates(session, .commands) { [commands = session.commands] in commands.eventsChanged() }
				.environment(\.radarrName, name)
				.id(session.generation).id(reference))
	}
}

extension RadarrSession {
	func movieMatches(tmdb: Int) async throws -> [MovieSummary] {
		try await withClient { try await $0.movies().filter { $0.tmdbId == tmdb } }
	}
}

private struct LinkedMovie: View {
	let session: RadarrSession
	let generation: UUID
	let name: String
	let tmdb: Int
	@State private var matches: [MovieSummary]?
	@State private var problem: ConnectionForm.Model.Problem?

	var body: some View {
		if generation != session.generation {
			ContentUnavailableView("Connection changed", systemImage: "arrow.clockwise")
		} else if let covers = session.covers, session.isConfigured {
			if let matches {
				if matches.isEmpty {
					ContentUnavailableView("Movie not found in \(name)", systemImage: "film")
				} else if matches.count == 1, let movie = matches.first {
					MovieDetail(id: movie.id, session: session, covers: covers, name: name).id(movie.id)
				} else {
					List(matches) { movie in
						NavigationLink {
							MovieDetail(id: movie.id, session: session, covers: covers, name: name).id(movie.id)
						} label: {
							VStack(alignment: .leading) {
								Text(movie.title ?? "Movie")
								Text("Radarr #\(movie.id)").foregroundStyle(.secondary)
							}
						}
					}.navigationTitle("Choose a movie in \(name)")
				}
			} else if let problem {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") { self.problem = nil }
			} else {
				ProgressView("Finding movie in \(name)").task {
					do {
						let rows = try await session.movieMatches(tmdb: tmdb)
						guard !Task.isCancelled, generation == session.generation else { return }
						matches = rows
					} catch {
						guard !Task.isCancelled, generation == session.generation else { return }
						problem = ConnectionForm.Model.Problem(error)
					}
				}
			}
		} else {
			ContentUnavailableView("Configure \(name) in Settings", systemImage: "gearshape")
		}
	}
}
