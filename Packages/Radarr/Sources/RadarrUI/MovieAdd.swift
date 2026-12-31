import CommonUI
import RadarrAPI
import SwiftUI

struct MovieAdd: View {
	@State private var model: Model
	@State private var retry = UUID()
	@State private var operation: Task<Void, Never>?
	private let name: String
	private let openMovie: (Int) -> Void

	init(session: RadarrSession, movie: LookupMovie, name: String, openMovie: @escaping (Int) -> Void) {
		_model = State(initialValue: Model(session: session, movie: movie))
		self.name = name
		self.openMovie = openMovie
	}

	var body: some View {
		Form {
			Section {
				Text(model.movie.displayTitle).font(.headline)
				LabeledContent("Radarr", value: name)
			}
			if model.session.exclusions[model.movie.id] != nil {
				Text("Check the pending import list exclusion in Discover before adding this movie.")
			} else if model.uncertain {
				Section {
					Text("This movie may already be saved. Checking the library won’t repeat the add or search.")
					Button("Check Library") { operation = Task { await model.checkLibrary() } }.disabled(model.busy)
				}
			} else if !model.submitting || model.busy {
				if let choices = model.choices {
					Group {
						MovieAddSettings(model: model, name: name, choices: choices, allowCollection: model.movie.hasCollection)
						Section {
							Button(model.search ? "Add and Search" : "Add Movie") {
								operation = Task { await model.submit() }
							}.disabled(!model.canAdd)
						}
					}.disabled(model.busy)
				}
				Button("Refresh Options", systemImage: "arrow.clockwise") { retry = UUID() }.disabled(model.busy)
			}
			if model.busy || model.submitting {
				ProgressView(model.submitting ? "Adding movie…" : "Checking Radarr…")
			}
			#if !os(iOS)
				if let problem = model.problem { errorCard(problem) }
			#endif
		}
		.navigationTitle("Add Movie")
		.task(id: retry) { await model.load() }
		.onDisappear { operation?.cancel() }
		.onChange(of: model.savedID) { if let id = model.savedID { openMovie(id) } }
		#if os(iOS)
			.toolbar(.hidden, for: .tabBar)
			.panel(item: $model.problem) { errorCard($0) }
		#endif
	}

	private func errorCard(_ problem: Model.Problem) -> some View {
		ErrorPanelCard(error: problem) { model.problem = nil }
	}
}

struct MovieAddSettings: View {
	@Bindable var model: MovieAdd.Model
	let name: String
	let choices: MovieAddChoices
	let allowCollection: Bool

	var body: some View {
		destination
		policy
	}

	@ViewBuilder private var destination: some View {
		Section("Library") {
			NavigationLink {
				RootFolders(model: model.session.rootFolders, name: name, selection: $model.root)
			} label: {
				LabeledContent("Root Folder", value: model.folder?.path ?? "Choose")
			}
			if choices.profiles.isEmpty {
				Text("Create a quality profile in Radarr, then refresh options.")
			} else {
				Picker("Quality Profile", selection: $model.profile) {
					Text("Choose").tag(nil as MovieAddChoices.Profile?)
					ForEach(choices.profiles) { profile in Text(profile.name).tag(Optional(profile)) }
				}
			}
		}
		Section("Tags") {
			if choices.tags.isEmpty { Text("No tags configured").foregroundStyle(.secondary) }
			ForEach(choices.tags) { tag in
				Toggle(tag.label, isOn: Binding(get: { model.tags.contains(tag) }, set: { selected in
					if selected { model.tags.insert(tag) } else { model.tags.remove(tag) }
				}))
			}
		}
	}

	@ViewBuilder private var policy: some View {
		Section {
			Picker("Monitor", selection: $model.monitor) {
				Text("Movie Only").tag(MovieMonitor.movieOnly)
				if allowCollection { Text("Movie and Collection").tag(MovieMonitor.movieAndCollection) }
				Text("None").tag(MovieMonitor.none)
			}
		} footer: {
			switch model.monitor {
			case .none: Text("Save this movie without monitoring new releases.")
			case .movieOnly: Text("Monitor releases of this movie without changing collection monitoring.")
			case .movieAndCollection:
				let title = model.movie.collection?.title ?? "this collection"
				Text("Radarr will monitor \(title) and may automatically add and download other movies in it.")
			}
		}
		Section {
			Picker("Minimum Availability", selection: $model.availability) {
				Text("Announced").tag(MovieAvailability.announced)
				Text("In Cinemas").tag(MovieAvailability.inCinemas)
				Text("Released").tag(MovieAvailability.released)
			}
			Toggle("Search on Add", isOn: $model.search)
		} footer: {
			Text("Availability sets when Radarr considers the movie available. Searching now may start a download.")
		}
	}
}
