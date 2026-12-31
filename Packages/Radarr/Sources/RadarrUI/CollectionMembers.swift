import CommonUI
import RadarrAPI
import SwiftUI
import SwiftUINavigation

struct CollectionMembers: View {
	@MainActor @Observable final class Model {
		@CasePathable enum Destination: Hashable, Sendable { case detail(Int), add(LookupMovie) }
		let session: RadarrSession
		private let generation: UUID
		var destination: Destination?
		var problem: CollectionsScreen.Model.Problem?
		var selection: Int?

		init(session: RadarrSession) {
			self.session = session
			generation = session.generation
		}

		func open(_ tmdb: Int) async {
			guard generation == session.generation, !Task.isCancelled else { return }
			problem = nil
			do {
				let result: Destination? = try await session.withClient { client in
					if let movie = try await client.libraryMovie(tmdbId: tmdb) { return .detail(movie.id) }
					guard let query = MovieLookupQuery(.tmdb, String(tmdb)) else { return nil }
					return try await client.lookupMovies(query).first.map(Destination.add)
				}
				guard generation == session.generation, !Task.isCancelled else { return }
				if let result { destination = result } else { problem = .metadata }
			} catch {
				guard generation == session.generation, !Task.isCancelled else { return }
				problem = .unavailable
			}
			selection = nil
		}
	}

	@State private var model: Model
	let name: String
	let tmdb: Int

	init(session: RadarrSession, name: String, tmdb: Int) {
		_model = State(initialValue: Model(session: session))
		self.name = name
		self.tmdb = tmdb
	}

	var body: some View {
		let session = model.session
		let store = session.collections
		let item = store.snapshot?.collection(tmdb)
		List {
			CollectionStatus(store: store)
			if let item, let snapshot = store.snapshot {
				Section {
					LabeledContent("Monitoring", value: item.monitored.map { $0 ? "On" : "Off" } ?? "Unknown")
					NavigationLink("Edit Collection Policy") {
						CollectionEditor(session: session, name: name, items: [item])
					}.disabled(!store.canChangeCollections)
				}
				#if !os(iOS)
					if let problem = model.problem { ErrorPanelCard(error: problem) { model.problem = nil } }
				#endif
				Section("Movies") {
					let rows = snapshot.rows(item, unverifiedMovieIDs: session.edits.unverifiedMovieIDs)
					if rows.isEmpty { Text("No movie metadata available. Try refreshing collections.") }
					ForEach(rows) { row in
						Button { model.selection = row.tmdb } label: {
							HStack {
								VStack(alignment: .leading) {
									Text(row.title).font(.headline)
									Text(row.state.rawValue).font(.subheadline).foregroundStyle(.secondary)
								}
								Spacer()
								if let key = row.tmdb, model.selection == key { ProgressView() }
							}.accessibilityElement(children: .combine)
						}.disabled(row.tmdb == nil || model.selection != nil)
					}
				}
			} else if store.snapshot != nil {
				ContentUnavailableView("Collection not found", systemImage: "film.stack")
			}
		}
		.navigationTitle(item?.label ?? "Collection")
		.modifier(CollectionLoading(session: session))
		.task(id: model.selection) { if let key = model.selection { await model.open(key) } }
		.navigationDestination(item: $model.destination.detail) { id in
			if let covers = session.covers {
				AnyView(MovieDetail(id: id, session: session, covers: covers, name: name).id(id))
			}
		}
		.navigationDestination(item: $model.destination.add) { movie in
			MovieAdd(session: session, movie: movie, name: name) { model.destination = .detail($0) }
		}
		#if os(iOS)
			.panel(item: $model.problem) { problem in ErrorPanelCard(error: problem) { model.problem = nil } }
		#endif
	}
}
