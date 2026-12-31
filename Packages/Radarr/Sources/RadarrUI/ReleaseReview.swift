import CommonUI
import RadarrAPI
import SwiftUI

struct ReleaseReview: View {
	@Environment(\.radarrInstallationName) private var name
	@Bindable var model: Model
	@State private var pending: Confirmation?

	var body: some View {
		Section("Download on \(name)") {
			if let attempt = model.attempt {
				activity(attempt)
			} else if model.expired {
				Text("This result is no longer available. Search again and select a release.")
				Button("Search again") { Task { await model.searchAgain() } }
			} else if model.declined {
				Text("Request declined. Return to the results to review another release.")
			} else if model.current {
				if let movies = model.movies {
					if movies.isEmpty {
						Text("Add a movie to this library before requesting a download.")
					} else {
						choices(movies)
					}
				} else if model.loading {
					ProgressView("Loading movie matches…")
				} else {
					Button("Reload library") { Task { await model.loadMovies() } }
				}
			}
			if let problem = model.problem {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Dismiss") { model.problem = nil }
			}
		}
		.task(id: model.current) { await model.loadMovies() }
		.confirmationDialog(
			"Request download on \(name)?", isPresented: Binding(
				get: { pending != nil }, set: { if !$0 { pending = nil } }),
			titleVisibility: .visible, presenting: pending
		) { selection in
			Button(selection.overriding ? "Override and download" : "Request download") {
				Task { await model.submit(selection) }
			}
			Button("Cancel", role: .cancel) {}
		} message: { selection in
			let warning = selection.overriding ? "This bypasses Radarr’s automatic decision. " : ""
			Text("""
				Movie: \(selection.movie)
				Release: \(selection.release)
				Indexer: \(selection.indexer)
				\(warning)Radarr will send this release to its download client.
				""")
		}
	}

	@ViewBuilder private func choices(_ movies: [MovieSummary]) -> some View {
		let selected = movies.first { $0.id == model.movieID }
		NavigationLink {
			MovieMatchPicker(movies: movies, selection: $model.movieID)
		} label: {
			VStack(alignment: .leading) {
				Text("Movie").font(.subheadline).foregroundStyle(.secondary)
				Text(selected?.reviewTitle ?? "Choose a movie")
			}
		}
		if let mapped = model.row.mappedMovieId, mapped != model.movieID {
			if let selected, model.row.canTarget(selected.id) {
				Text("Replace match #\(mapped) for this download only. Keep the release quality and languages.")
			} else {
				Text("Cannot replace match #\(mapped) without complete quality and language information.")
			}
		} else if model.row.mappedMovieId == nil {
			Text("Radarr didn’t match this release. Check the movie before downloading.")
		}
		if model.needsOverride {
			Toggle(model.row.isRejected ? "Override rejection" : "Download without approval", isOn: $model.overrideRejection)
		}
		Button("Review download…") { pending = model.confirmation }
			.disabled(model.confirmation == nil)
	}

	@ViewBuilder private func activity(_ attempt: ReleaseGrabs.Attempt) -> some View {
		Text(attempt.selection.movie)
		switch attempt.state {
		case .sending: ProgressView("Requesting download…")
		case .accepted: Label("Radarr accepted the request", systemImage: "checkmark.circle")
		case .uncertain:
			Label("Download not confirmed. Activity may be from an earlier request. Nothing will be resent.",
				systemImage: "exclamationmark.triangle")
		}
		if attempt.checking {
			ProgressView("Checking queue and history…")
		} else if attempt.state != .sending {
			LabeledContent("Queue", value: evidence(attempt.queueMatch, match: "Similar transfer"))
			LabeledContent("Movie history", value: evidence(attempt.historyMatch, match: "Matching grab"))
			Button("Check queue and history again") { Task { await model.checkActivity() } }
		}
	}

	private func evidence(_ found: Bool?, match: String) -> String {
		guard let found else { return "Unavailable" }
		return found ? match : "Not on first page"
	}
}

private struct MovieMatchPicker: View {
	let movies: [MovieSummary]
	@Binding var selection: Int?
	@State private var search = ""
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		let matches = movies.filter { search.isEmpty || $0.reviewTitle.localizedStandardContains(search) }
		List(matches) { movie in
			Button {
				selection = movie.id
				dismiss()
			} label: {
				HStack {
					Text(movie.reviewTitle)
					if selection == movie.id { Image(systemName: "checkmark") }
				}
			}
			.accessibilityAddTraits(selection == movie.id ? .isSelected : [])
		}
		.overlay { if matches.isEmpty { ContentUnavailableView.search(text: search) } }
		.searchable(text: $search)
		.navigationTitle("Choose Movie")
		.privacySensitive()
	}
}
