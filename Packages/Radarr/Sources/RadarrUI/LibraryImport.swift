import CommonUI
import RadarrAPI
import SwiftUI

struct LibraryImport: View {
	@State private var model: Model
	@State private var matching: Row?
	@State private var confirming = false
	@State private var scan = UUID()
	let name: String

	init(session: RadarrSession, name: String) {
		_model = State(initialValue: Model(session: session))
		self.name = name
	}

	var body: some View {
		List {
			Section {
				if model.busy {
					ProgressView("Checking library…")
				} else if model.stale {
					Button("Scan unavailable. Retry", systemImage: "arrow.clockwise") { scan = UUID() }
					if !model.rows.isEmpty { Text("Showing previous folders") }
				} else if model.rows.isEmpty {
					Text("No unmapped folders found")
				}
				if model.incomplete { Text("Some folders couldn’t be read. Check root folder access.") }
				if model.submitted > 0, !model.busy {
					Text("Confirmed \(model.confirmed) of \(model.submitted) movies")
					if model.confirmed < model.submitted { Text("Review the remaining folders. Nothing was retried.") }
				}
				if model.pendingCount > 0 {
					Text("\(model.pendingCount) pending. Scan again to check Radarr without repeating the import.")
				}
			} header: {
				Text(verbatim: name).textCase(nil)
			}
			if !model.rows.isEmpty {
				options.disabled(!model.ready)
				Section {
					ForEach(model.rows) { row in folder(row) }
				} header: {
					Text("Unmapped folders · \(model.selected.count) selected")
				} footer: {
					Text("Choose a match to include a folder. Radarr will scan existing files in place.")
				}.disabled(!model.ready)
			}
			#if !os(iOS)
				if let problem = model.problem { ErrorPanelCard(error: problem) { model.problem = nil } }
			#endif
		}
		.navigationTitle("Import Library")
		.toolbar {
			Button("Scan again", systemImage: "arrow.clockwise") { scan = UUID() }.disabled(model.busy)
			Button("Import…") { confirming = true }.disabled(!model.canSubmit)
		}
		.task(id: scan) { await model.scan() }
		.sheet(item: $matching) { row in LibraryMatch(model: model, row: row) }
		.confirmationDialog("Import into \(name)?", isPresented: $confirming, titleVisibility: .visible) {
			Button("Import \(model.selected.count) folders") { Task { await model.submit() } }
		} message: {
			Text("Radarr will add the selected movies at their existing paths. No files will be moved or deleted.")
		}
		#if os(iOS)
			.panel(item: $model.problem) { problem in ErrorPanelCard(error: problem) { model.problem = nil } }
		#endif
	}

	private var options: some View {
		Section("For selected movies") {
			if model.profiles.isEmpty {
				Text("No quality profiles available")
			} else {
				Picker("Quality profile", selection: $model.profile) {
					Text("Choose").tag(MovieAddChoices.Profile?.none)
					ForEach(model.profiles) { profile in Text(profile.name).tag(Optional(profile)) }
				}
			}
			Picker("Minimum availability", selection: $model.availability) {
				ForEach(MovieAvailability.allCases, id: \.self) { Text($0.label).tag($0) }
			}
			Toggle("Monitor movies", isOn: $model.monitored)
		}
	}

	private func folder(_ row: Row) -> some View {
		Button {
			matching = row
		} label: {
			VStack(alignment: .leading, spacing: 5) {
				Text(verbatim: row.path).font(.headline).foregroundStyle(.primary)
				if model.session.libraryImports[row.id] != nil {
					Label("Awaiting confirmation", systemImage: "clock")
				} else if let movie = model.selected[row.id] {
					Label(identity(movie), systemImage: "checkmark.circle.fill")
					if let warning = model.restriction(movie.id) ?? duplicate(movie) {
						Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.primary)
					}
				} else {
					Label("Find a match", systemImage: "magnifyingglass")
				}
			}.accessibilityElement(children: .combine)
		}.disabled(model.session.libraryImports[row.id] != nil)
	}

	private func duplicate(_ movie: LookupMovie) -> String? {
		model.selected.values.filter { $0.id == movie.id }.count > 1 ? "Duplicate match. Choose another movie." : nil
	}
}

private func identity(_ movie: LookupMovie) -> String {
	let year = movie.year.map { String($0) } ?? "Year unknown"
	return "\(movie.title ?? movie.originalTitle ?? "Untitled") (\(year)) · TMDB \(movie.id)"
}

private struct LibraryMatch: View {
	let model: LibraryImport.Model
	let row: LibraryImport.Row
	@Environment(\.dismiss) private var dismiss
	@State private var term: String
	@State private var scope = MovieLookupQuery.Scope.title
	@State private var matches: [LookupMovie]?
	@State private var finished: Request?
	@State private var problem: LibraryImport.Problem?
	@State private var retry = UUID()

	init(model: LibraryImport.Model, row: LibraryImport.Row) {
		self.model = model
		self.row = row
		_term = State(initialValue: row.name)
	}

	private struct Request: Equatable {
		let query: MovieLookupQuery?
		let retry: UUID
	}

	var body: some View {
		let request = Request(query: MovieLookupQuery(scope, term), retry: retry)
		NavigationStack {
			List {
				Section {
					Text(verbatim: row.path).foregroundStyle(.secondary)
					Picker("Search by", selection: $scope) {
						Text("Title").tag(MovieLookupQuery.Scope.title)
						Text("TMDB ID").tag(MovieLookupQuery.Scope.tmdb)
					}
					TextField(scope == .title ? "Movie title" : "TMDB ID", text: $term).autocorrectionDisabled()
					if model.selected[row.id] != nil {
						Button("Exclude Folder") {
							model.choose(nil, for: row); dismiss()
						}
					}
				}
				Section("Suggested matches") {
					if request.query == nil {
						Text("Enter a title or a valid TMDB ID.")
					} else if finished != request {
						ProgressView("Finding movies…")
					} else if let matches {
						if matches.isEmpty { Text("No matches. Try another title or TMDB ID.") }
						ForEach(matches) { movie in
							Button {
								model.choose(movie, for: row)
								dismiss()
							} label: {
								VStack(alignment: .leading) {
									Text(identity(movie))
									if let reason = model.restriction(movie.id) { Text(reason).font(.caption) }
								}
							}.disabled(model.restriction(movie.id) != nil)
						}
					} else {
						Button("Retry") { retry = UUID() }
					}
				}
				#if !os(iOS)
					if let problem { ErrorPanelCard(error: problem) { self.problem = nil } }
				#endif
			}
			.navigationTitle("Match Folder")
			.toolbar { Button("Cancel") { dismiss() } }
			.task(id: request) {
				matches = nil
				problem = nil
				guard let query = request.query else { return }
				do {
					try await Task.sleep(for: .milliseconds(300))
					let results = try await model.lookup(query)
					if !Task.isCancelled { matches = results }
				} catch {
					if !Task.isCancelled { problem = LibraryImport.Problem(error) }
				}
				if !Task.isCancelled { finished = request }
			}
			#if os(iOS)
				.panel(item: $problem) { error in ErrorPanelCard(error: error) { problem = nil } }
			#endif
		}
	}
}
