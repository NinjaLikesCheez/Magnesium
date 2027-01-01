import CommonUI
import RadarrAPI
import SwiftUI

extension MediaPolicyEditor {
	@ViewBuilder var naming: some View {
		Section("Characters") {
			toggle("Rename movies", .renameMovies)
			toggle("Replace illegal characters", .replaceIllegalCharacters)
			choice("Replace colons", .colonReplacementFormat,
				labels: ["delete": "Remove", "dash": "Dash", "spaceDash": "Space then dash",
					"spaceDashSpace": "Spaced dash", "smart": "Smart"])
		}
		Section {
			input("Movie file format", .standardMovieFormat)
			tokens("Append File Token", .standardMovieFormat, MediaPolicy.fileTokens)
			let file = binding(.standardMovieFormat)
			Button("Append Optional Edition") { file.wrappedValue += "{ [Edition Tags]}" }
		} header: { Text("File names") } footer: {
			Text("Keep separators inside the edition token so Radarr can omit them when an edition is missing. "
				+ "With renaming off, Radarr keeps the original file name.")
		}
		Section("Movie folders") {
			input("Movie folder format", .movieFolderFormat)
			tokens("Append Folder Token", .movieFolderFormat, MediaPolicy.folderTokens)
		}
		Section {
			if let example = model.example {
				LabeledContent("File", value: example.movieExample)
				LabeledContent("Folder", value: example.movieFolderExample)
			}
			if model.previewing {
				ProgressView("Requesting examples…")
			} else {
				Button("Preview Draft on Radarr") { Task { await model.preview() } }.disabled(model.invalid != nil)
			}
		} header: { Text("Server examples") } footer: {
			Text("Check both examples before saving. These use Radarr’s sample movie, not your files.")
		}
		Section {
			NavigationLink("Preview Organizing a Movie") { NamingPolicyMovies(model: model, name: name) }
				.disabled(model.dirty)
		} footer: {
			Text("Organize uses saved rules. Save or discard edits before previewing an existing movie.")
		}
	}

	private func tokens(_ title: String, _ field: MediaPolicy.Field, _ options: [String]) -> some View {
		let format = binding(field)
		return Menu(title) {
			ForEach(options, id: \.self) { token in
				Button(token) { format.wrappedValue += "{\(token)}" }
			}
		}
	}
}

private struct NamingPolicyMovies: View {
	let model: MediaPolicies.Model
	let name: String
	@State private var movies: [MovieSummary]?
	@State private var failed = false
	@State private var filter = ""
	@State private var request = UUID()

	var body: some View {
		List {
			if model.current {
				if let movies {
					let matches = movies.filter { filter.isEmpty || $0.title?.localizedCaseInsensitiveContains(filter) == true }
					if matches.isEmpty { Text("No matching movies with files") }
					ForEach(matches) { movie in
						let title = movie.title ?? "Movie \(movie.id)"
						NavigationLink {
							MovieMaintenance(session: model.session, id: movie.id, name: name, title: title)
						} label: {
							LabeledContent(title, value: movie.year.map { String($0) } ?? "")
						}
					}
				} else if failed {
					ErrorPanelCard(error: ConnectionForm.Model.Problem.offline, primaryButtonTitle: "Retry") { request = UUID() }
				} else {
					ProgressView("Loading movies…")
				}
			}
		}
		.navigationTitle("Choose a Movie")
		.privacySensitive()
		.searchable(text: $filter)
		.task(id: request) {
			guard model.current else { return }
			failed = false
			do {
				let rows = try await model.session.withClient { try await $0.movies() }
				guard model.current else { return }
				movies = rows.filter { $0.hasFile == true }.sorted { ($0.title ?? "") < ($1.title ?? "") }
			} catch { if !Task.isCancelled { failed = true } }
		}
	}
}
