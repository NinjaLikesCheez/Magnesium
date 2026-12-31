import CommonUI
import RadarrAPI
import SwiftUI

struct Movies: View {
	typealias Detail = @MainActor (Int, MovieCovers) -> AnyView

	@Environment(\.dynamicTypeSize) private var size
	@Environment(\.scenePhase) private var phase
	#if DEBUG
		@Environment(\.radarrScreen) private var screen
	#endif
	@State private var model: Model
	@State private var results: [MovieSummary]?
	@State private var retry = UUID()
	@State private var showingFilters = false
	@State private var selecting = false
	@State private var editingSelection = false
	@State private var removal: MovieRemoval.Model?
	@State private var displayedQuery: Query?
	private let name: String
	private let detail: Detail?

	init(session: RadarrSession, name: String, defaults: UserDefaults, detail: Detail? = nil) {
		_model = State(initialValue: Model(session: session, defaults: defaults))
		self.name = name
		self.detail = detail
	}

	struct Query: Equatable {
		let generation: UUID
		let revision: UUID
		let unverifiedMovieIDs: Set<Int>
		let search: String
		let choices: MovieChoices
		let saved: MovieFilter?
		let active: Bool

		@MainActor init(_ model: Model, active: Bool) {
			generation = model.session.generation
			revision = model.revision
			unverifiedMovieIDs = model.edits.unverifiedMovieIDs
			search = model.search
			choices = model.choices
			saved = model.saved.active
			self.active = active
		}

		@MainActor func run(_ model: Model, display: ([MovieSummary]) -> Void) async {
			guard let covers = model.covers, let movies = model.movies,
				let rows = try? await choices.visible(
					movies, search: search, rules: saved?.filters, unverifiedMovieIDs: unverifiedMovieIDs),
				!Task.isCancelled, self == Query(model, active: active)
			else { return }
			display(rows)
			guard active else { return }
			await covers.preload(rows.prefix(6).map { MovieCover(movieID: $0.id, revision: $0.posterRevision) })
		}
	}

	var body: some View {
		let query = Query(model, active: phase == .active)
		ScrollView {
			#if !os(iOS)
				if let problem = model.problem { errorCard(problem) }
			#endif
			if model.saved.unavailable {
				Button("Saved filter unavailable. Using local filter. Dismiss") { model.saved.apply(nil) }
			} else if model.saved.active != nil && model.saved.unsupported {
				Button("Saved filters unsupported. Use local filter") { model.saved.apply(nil) }
			} else if model.saved.active != nil && model.saved.stale {
				Button("Showing cached filter. Retry") { retry = UUID() }
			}
			if let result = model.edits.removal {
				RemovalResult(model: result, name: name).padding(.horizontal)
			}
			content
		}
		.navigationTitle(name)
		#if DEBUG
			.onAppear { screen(.movies(model)) }
		#endif
		.searchable(text: $model.search, prompt: "Titles and aliases")
		.toolbar {
			NavigationLink {
				Discover(session: model.session, name: name)
			} label: {
				Label("Discover", systemImage: "sparkles")
			}
			if let detail, let covers = model.covers {
				NavigationLink {
					MovieLookup(session: model.session, name: name, covers: covers, detail: detail)
				} label: {
					Label("Find a Movie", systemImage: "magnifyingglass.circle")
				}
			}
			SearchJobsButton(commands: model.session.commands)
			if model.isStale {
				Button("Showing cached movies. Retry", systemImage: "exclamationmark.triangle") { retry = UUID() }
			}
			Menu("Movie options", systemImage: "arrow.up.arrow.down") {
				Button("Select Movies", systemImage: "checkmark.circle") { selecting = true }
					.disabled(selecting || model.movies?.isEmpty != false)
				filterButton
				Picker("Sort by", selection: $model.choices.order) {
					Text("Title").tag(MovieChoices.Order.title)
					Text("Newest Year").tag(MovieChoices.Order.year)
					Text("Largest First").tag(MovieChoices.Order.size)
				}
				Button("Refresh", systemImage: "arrow.clockwise") { retry = UUID() }
				if let results, !results.isEmpty {
					Button("Remove Movies…", systemImage: "trash", role: .destructive) {
						removal = MovieRemoval.Model(library: model, rows: results)
					}.disabled(selecting || model.failed || displayedQuery != query || model.edits.removal != nil)
				}
				NavigationLink("Collections") { CollectionsScreen(session: model.session, name: name) }
				NavigationLink("Root Folders") { RootFolders(model: model.session.rootFolders, name: name) }
				NavigationLink("Tags") { TagManager(session: model.session, name: name) }
				NavigationLink("Provider Tests") { ProviderChecks(session: model.session, name: name) }
				NavigationLink("Import Library") { LibraryImport(session: model.session, name: name) }
				NavigationLink("Recent RSS Releases") { ReleaseBrowser(session: model.session, scope: .rss) }
				NavigationLink("Connection Settings") {
					ConnectionForm(session: model.session, name: name)
						#if os(iOS)
							.toolbar(.hidden, for: .tabBar)
						#endif
				}
			}
		}
		.sheet(isPresented: $showingFilters) { SavedMovieFilters(library: model, name: name) }
		.safeAreaInset(edge: .bottom) {
			if selecting {
				HStack {
					Button("Cancel") {
						model.bulkSelection.removeAll()
						selecting = false
					}
					Spacer()
					Button("Edit Selected (\(model.bulkSelection.count))") { editingSelection = true }
						.buttonStyle(.borderedProminent)
						.disabled(model.bulkSelection.isEmpty || !model.bulkSelection.keys.allSatisfy { model.edits.canEdit($0) })
				}.padding().background(.regularMaterial)
			}
		}
		.sheet(isPresented: $editingSelection) {
			NavigationStack { BulkMovieEditor(library: model, name: name) }
		}
		.onChange(of: editingSelection) {
			if !editingSelection && model.bulkSelection.isEmpty { selecting = false }
		}
		.sheet(item: $removal) { MovieRemoval(model: $0, name: name) }
		.refreshable { await model.refresh() }
		.radarrUpdates(model.session, .movies, busy: { model.liveRefreshBlocked }, refresh: { await model.refreshVisible() })
		.onChange(of: model.session.commands.refreshID) { retry = UUID() }
		.onChange(of: model.edits.fileRevision) { retry = UUID() }
		.task(id: phase == .active ? retry : nil) {
			if phase == .active { await model.refresh() }
		}
		.task(id: query) {
			await query.run(model) {
				results = $0
				displayedQuery = query
			}
		}
		.navigationDestination(item: $model.selected) { id in
			if let detail, let covers = model.covers { detail(id, covers) }
		}
		#if os(iOS)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
	}

	private func errorCard(_ problem: ConnectionForm.Model.Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") {
			model.problem = nil
			retry = UUID()
		}
	}

	private var grid: Bool { model.choices.posters && !size.isAccessibilitySize }
	private var columns: [GridItem] {
		grid
			? [GridItem(.adaptive(minimum: 145, maximum: 240), spacing: 16, alignment: .top)]
			: [GridItem(.flexible())]
	}

	@ViewBuilder private var content: some View {
		if model.movies?.isEmpty == true {
			ContentUnavailableView("No movies in this library", systemImage: "film")
		} else if let results, let covers = model.covers {
			controls(count: results.count)
			ForEach(model.edits.problems.keys.sorted(), id: \.self) { id in
				VStack {
					if let movie = model.movies?.first(where: { $0.id == id }) {
						Text(movie.displayTitle).font(.headline).privacySensitive()
					}
					MovieEditError(id: id, edits: model.edits)
				}.padding(.horizontal)
			}
			if results.isEmpty {
				ContentUnavailableView {
					Label("No matching movies", systemImage: "magnifyingglass")
				} description: {
					Text("Try a different title or filter.")
				} actions: {
					Button("Clear Search and Filters") {
						model.search = ""
						model.saved.apply(nil)
						model.choices.filter = .all
					}
				}
			} else {
				LazyVGrid(columns: columns, spacing: grid ? 22 : 12) {
					ForEach(results) { movie in
						cell(movie, covers: covers)
					}
				}.padding(.horizontal).padding(.bottom)
			}
		} else if model.failed {
			ContentUnavailableView {
				Label("Movies unavailable", systemImage: "film")
			} description: {
				Text("Check your Radarr connection and try again.")
			} actions: {
				Button("Retry") { retry = UUID() }
			}
		} else if grid {
			LazyVGrid(columns: columns, spacing: 22) {
				ForEach(0..<8, id: \.self) { _ in
					VStack(alignment: .leading, spacing: 9) {
						RoundedRectangle(cornerRadius: 12).fill(.quaternary).aspectRatio(2.0 / 3, contentMode: .fit)
						Text(verbatim: "Movie title").font(.headline)
						Text(verbatim: "Year and status").font(.subheadline)
					}.redacted(reason: .placeholder)
				}
			}.padding(.horizontal).padding(.top, 44)
				.accessibilityElement(children: .ignore).accessibilityLabel("Loading movies")
		} else {
			LoadingRows("Loading movies", layout: .poster, count: 5).padding(.horizontal).padding(.top, 44)
		}
	}

	private func cell(_ movie: MovieSummary, covers: MovieCovers) -> some View {
		let layout = grid || size.isAccessibilitySize
			? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
			: AnyLayout(HStackLayout())
		return layout {
			let row = MovieRow(
				movie: movie, covers: covers, grid: grid, locationUnverified: model.edits.locationUnverified(movie.id))
			if selecting {
				let checked = model.bulkSelection[movie.id] != nil
				Button {
					model.bulkSelection[movie.id] = checked ? nil : movie
				} label: {
					VStack(alignment: .leading) {
						row
						Label(checked ? "Selected" : "Select", systemImage: checked ? "checkmark.circle.fill" : "circle")
							.foregroundStyle(Color.accentColor).frame(minHeight: 44)
					}
				}.buttonStyle(.plain).accessibilityAddTraits(checked ? .isSelected : [])
				.disabled(!checked && !model.edits.canEdit(movie.id))
			} else if detail != nil {
				Button {
					if model.movies?.contains(where: { $0.id == movie.id }) == true { model.selected = movie.id }
				} label: {
					row
				}.buttonStyle(.plain)
			} else {
				row
			}
			if !selecting { MonitoringButton(movie: movie, edits: model.edits, compact: !grid && !size.isAccessibilitySize) }
		}
	}

	private var filterButton: some View {
		Button("Saved Filters", systemImage: "line.3.horizontal.decrease.circle") { showingFilters = true }
	}

	private func controls(count: Int) -> some View {
		HStack {
			Menu {
				Section("On This Device") {
					ForEach(MovieChoices.Filter.allCases, id: \.self) { choice in
						Button {
							model.saved.apply(nil)
							model.choices.filter = choice
						} label: {
							if model.saved.active == nil && model.choices.filter == choice {
								Label(choice.label, systemImage: "checkmark")
							} else { Text(choice.label) }
						}
					}
				}
				filterButton
			} label: {
				HStack(spacing: 6) {
					Text(model.saved.active?.label ?? model.choices.filter.label).font(.headline)
					Text(count, format: .number).foregroundStyle(.secondary).monospacedDigit()
					Image(systemName: "chevron.down").font(.caption.bold()).accessibilityHidden(true)
				}.frame(minHeight: 44)
			}.tint(.primary).accessibilityHint("Filter movies")
			Spacer()
			if !size.isAccessibilitySize {
				Picker("Layout", selection: $model.choices.posters) {
					Image(systemName: "square.grid.2x2").accessibilityLabel("Posters").tag(true)
					Image(systemName: "list.bullet").accessibilityLabel("List").tag(false)
				}.pickerStyle(.segmented).frame(width: 104)
			}
		}.padding(.horizontal)
	}
}
