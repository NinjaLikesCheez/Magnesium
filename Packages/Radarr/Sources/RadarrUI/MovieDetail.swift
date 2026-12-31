import CommonArrUI
import CommonUI
import RadarrAPI
import SwiftUI

struct MovieDetail: View {
	private let covers: MovieCovers
	private let session: RadarrSession
	private let id: Int
	private let name: String
	@State private var model: Model
	@State private var removal: MovieRemoval.Model?
	@State private var fileManager: MovieFiles.Model?
	@State private var artwork = MediaHeroState(backdropLabel: "Movie backdrop")
	@State private var poster: CGImage?
	@Environment(\.scenePhase) private var phase
	#if DEBUG
		@Environment(\.radarrScreen) private var screen
	#endif

	init(id: Int, session: RadarrSession, covers: MovieCovers, name: String) {
		self.name = name
		self.id = id
		self.session = session
		self.covers = covers
		_model = State(initialValue: Model(id: id, session: session))
	}

	var body: some View {
		destination.sheet(item: $removal) { MovieRemoval(model: $0, name: name) }
			.sheet(item: $fileManager) { MovieFiles(model: $0, name: name) }
	}

	@ViewBuilder private var destination: some View {
		if model.removed {
			if let result = model.edits.removal, result.selection.contains(id) {
				RemovalResult(model: result, name: name).padding()
			}
			ContentUnavailableView {
				Label("Movie not found", systemImage: "film")
			} description: {
				Text("This movie may have been removed from the library.")
			} actions: {
				Button("Retry") {
					poster = nil
					artwork = MediaHeroState(backdropLabel: "Movie backdrop")
					model = Model(id: id, session: session)
				}
			}
		} else {
			content
				.toolbar { SearchJobsButton(commands: session.commands) }
				#if os(iOS)
					.toolbar(.hidden, for: .tabBar)
				#endif
				#if DEBUG
					.onAppear { screen(.detail(model)) }
				#endif
				.refreshable { await model.refresh() }
				.radarrUpdates(session, .movies, busy: { model.liveRefreshBlocked }, refresh: { await model.refreshVisible() })
				.task(id: phase == .active ? session.commands.refreshID : nil) {
					if phase == .active { await model.refresh() }
				}
				.task(id: phase == .active ? model.movie.retry : nil) {
					if phase == .active, model.movie.retry != nil { await model.loadMovie() }
				}
				.task(id: phase == .active ? model.files.retry : nil) {
					if phase == .active, model.files.retry != nil { await model.files.load() }
				}
				.task(id: phase == .active ? model.credits.retry : nil) {
					if phase == .active, model.credits.retry != nil { await model.credits.load() }
				}
				.task(id: phase == .active ? model.extras.retry : nil) {
					if phase == .active, model.extras.retry != nil { await model.extras.load() }
				}
		}
	}

	@ViewBuilder private var content: some View {
		if let movie = model.movie.value {
			let summary = movie.summary
			let cover = MovieCover(movieID: id, revision: summary.posterRevision)
			let backdrop = MovieCover(movieID: id, kind: .fanart, revision: summary.fanartRevision)
			MediaDetailList(title: summary.displayTitle, fallback: "Movie", artwork: artwork) {
				MediaArtworkHero(
					title: summary.displayTitle, facts: movie.heroFacts, overview: movie.metadata.overview,
					artwork: artwork, poster: poster, posterLabel: "Movie poster", placeholder: "film"
				)
			} content: {
				status(model.movie, name: "Movie")
				if let search = model.search {
					SearchAction(search: search, title: "Automatic Search")
				}
				information(movie)
				secondary
				Section {
					if let result = model.edits.removal, result.selection.contains(id) {
						RemovalResult(model: result, name: name)
					} else {
						Button("Remove Movie…", role: .destructive) { removal = MovieRemoval.Model(detail: model) }
							.disabled(model.movie.problem != nil || model.edits.removal != nil)
							.disabled(session.commands.blocksMovieEdit(for: id))
					}
				}
			}
			.task(id: model.movie.revision) { await load(cover) }
			.task(id: model.movie.revision) { await load(backdrop) }
		} else {
			List {
				status(model.movie, name: "Movie")
				secondary
			}.navigationTitle("Movie")
		}
	}

	private func load(_ cover: MovieCover) async {
		guard covers.generation == session.generation, covers.installationID == session.installationID else { return }
		let image = try? await covers.image(cover)
		guard !Task.isCancelled, !model.removed, covers.generation == session.generation else { return }
		switch cover.kind {
		case .poster: poster = image
		case .fanart: artwork.backdrop = image
		}
	}

	@ViewBuilder private func status<Value>(_ part: Part<Value>, name: String, showingCache: Bool? = nil) -> some View {
		if let problem = part.problem {
			Section {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Retry \(name)") { part.retry = UUID() }
			} header: {
				let cached = showingCache ?? (part.value != nil)
				Text(cached ? "Showing cached \(name.lowercased())" : "Couldn’t load \(name.lowercased())")
			}
		} else if part.value == nil {
			ProgressView("Loading \(name.lowercased())")
		}
	}

	func collectionMembers(tmdb: Int) -> CollectionMembers {
		CollectionMembers(session: session, name: name, tmdb: tmdb)
	}

	@ViewBuilder private func information(_ movie: MovieDetails) -> some View {
		let summary = movie.summary
		Section("Library") {
			MovieMonitoringControls(movie: summary, edits: model.edits)
			NavigationLink {
				MovieSettingsEditor(session: session, edits: model.edits, id: id, name: name)
			} label: {
				Label("Edit movie", systemImage: "slider.horizontal.3")
			}.disabled(!model.edits.canEdit(id))
			NavigationLink {
				MovieMaintenance(session: session, id: id, name: name, title: summary.displayTitle)
			} label: { Label("Refresh, rescan or rename", systemImage: "wrench.and.screwdriver") }
			LabeledContent("Release status", value: summary.releaseStatus ?? "Unknown")
			let availability = summary.isAvailable.map { $0 ? "Available" : "Not yet available" }
			LabeledContent("Radarr availability", value: availability ?? "Unknown")
			let present = model.fileSnapshot.present
			let status = present.map { $0 ? "Listed by Radarr" : "Missing file" }
			let fallback = model.edits.locationUnverified(id) ? "Location unverified" : "Unknown"
			LabeledContent("Movie file", value: status ?? fallback)
			NavigationLink {
				MovieHistory(session: session, movieID: id)
			} label: {
				Label("Movie history", systemImage: "clock.arrow.circlepath")
			}
			NavigationLink {
				MovieBlocklist(session: session, movieID: id)
			} label: {
				Label("Movie blocklist", systemImage: "nosign")
			}
			if let collection = movie.metadata.collection {
				if let tmdb = collection.tmdbId, tmdb > 0, Int32(exactly: tmdb) != nil {
					NavigationLink {
						collectionMembers(tmdb: tmdb)
					} label: {
						LabeledContent("Collection", value: collection.title ?? "TMDB \(tmdb)")
					}
				} else if let title = collection.title, !title.isEmpty {
					LabeledContent("Collection", value: title)
				}
			}
		}
		NavigationLink {
			ReleaseBrowser(session: session, scope: .movie(id), movieTitle: summary.displayTitle).id(id)
		} label: {
			Label("Interactive Search", systemImage: "magnifyingglass")
		}
		NavigationLink {
			ReleasePush(session: session, movie: summary).id(id)
		} label: {
			Label("External Release", systemImage: "square.and.arrow.up")
		}
		Section("Release dates") {
			if movie.releases.isEmpty { Text("No announced dates").foregroundStyle(.secondary) }
			ForEach(movie.releases, id: \.label) { release in
				LabeledContent(release.label, value: release.formatted)
			}
			if let note = movie.metadata.physicalReleaseNote, !note.isEmpty {
				LabeledContent("Physical release note", value: note)
			}
		}
		if !movie.scores.isEmpty {
			Section("Ratings") {
				ForEach(movie.scores, id: \.source) { score in LabeledContent(score.source, value: score.score) }
			}
		}
	}

	@ViewBuilder private var secondary: some View {
		let snapshot = model.fileSnapshot
		status(model.files, name: "Files", showingCache: snapshot.showingCachedFiles)
		if let files = snapshot.rows {
			if !files.isEmpty, !snapshot.showingCachedFiles {
				if let manager = MovieFiles.Model(detail: model) {
					Button("Manage Movie Files", systemImage: "film.stack") { fileManager = manager }
						.disabled(!model.edits.canManageFiles(id))
				} else {
					Text("File management unavailable. Refresh to check again.").foregroundStyle(.secondary)
				}
			}
			ForEach(files.indices, id: \.self) { index in MovieFileSection(file: files[index]) }
			if files.isEmpty && model.movie.value == nil { Label("Missing file", systemImage: "minus.circle") }
		}
		status(model.extras, name: "Extras")
		if let extras = model.extras.value {
			Section("Extras · Read Only") {
				if extras.isEmpty { Text("No extra files").foregroundStyle(.secondary) }
				ForEach(extras.indices, id: \.self) { index in
					let extra = extras[index]
					VStack(alignment: .leading) {
						Text(extra.relativePath ?? extra.title ?? "Extra file").privacySensitive()
						let details = [extra.type?.capitalized, extra.languageTags?.joined(separator: ", ")]
						Text(details.compactMap { $0 }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
					}.accessibilityElement(children: .combine)
				}
			}
		}
		status(model.credits, name: "Credits")
		if let people = model.credits.value {
			let cast = people.cast
			let crew = people.crew
			if cast.isEmpty && crew.isEmpty {
				Section("Cast and crew") { Text("No credits listed").foregroundStyle(.secondary) }
			}
			credits("Cast", cast)
			credits("Crew", crew)
		}
	}

	@ViewBuilder private func credits(_ title: String, _ people: [MovieCredit]) -> some View {
		if !people.isEmpty {
			Section(title) {
				ForEach(people.indices, id: \.self) { index in
					let person = people[index]
					VStack(alignment: .leading) {
						Text(person.personName ?? "")
						if let role = person.character ?? person.job ?? person.department, !role.isEmpty {
							Text(role).font(.subheadline).foregroundStyle(.secondary)
						}
					}.accessibilityElement(children: .combine)
				}
			}
		}
	}
}
