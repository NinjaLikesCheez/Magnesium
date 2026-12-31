import CommonUI
import RadarrAPI
import SwiftUI

struct MovieRemoval: View {
	@Environment(\.dismiss) private var dismiss
	@Bindable var model: Model
	let name: String

	var body: some View {
		NavigationStack {
			List {
				#if !os(iOS)
					if let problem = model.problem { errorCard(problem) }
				#endif
				if model.submitted != nil {
					RemovalResult(model: model, name: name) { dismiss() }
				} else if model.busy {
					ProgressView("Checking selection and removing movies…")
				} else if let review = model.pending {
					confirmation(review)
				} else {
					choices
				}
			}
			.navigationTitle(model.pending == nil ? "Remove Movies" : "Review Removal")
			.toolbar {
				if model.submitted == nil {
					Button("Cancel", role: .cancel) {
						model.cancel()
						dismiss()
					}.disabled(model.busy)
				}
			}
			#if os(iOS)
				.panel(item: $model.problem) { errorCard($0) }
			#endif
		}
		.interactiveDismissDisabled(model.busy)
	}

	private func errorCard(_ problem: Model.Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: "Close") { dismiss() }
	}

	@ViewBuilder private var choices: some View {
		Section(name) {
			Toggle("Delete files on the server", isOn: $model.deleteFiles)
			Text("By default, files stay on disk. Deleting movie folders and their contents may be permanent.")
				.font(.footnote).foregroundStyle(.secondary)
		}
		Section {
			Toggle("Add import list exclusions", isOn: $model.addImportExclusion)
			Text("Import lists can add removed movies back. Exclusions prevent this without deleting files.")
				.font(.footnote).foregroundStyle(.secondary)
		}
		Section {
			Button("Review Selection (\(model.selection.count))") { model.review() }.disabled(!model.ready)
			if model.missingDeletionPath {
				Text("Can’t verify a selected movie’s folder. Keep files or refresh the library before deleting files.")
			} else if !model.selection.isEmpty && !model.ready {
				Text("Selection unavailable. Close and refresh before trying again.")
			}
		}
		Section("Movies") {
			ForEach(model.rows) { movie in
				let selected = model.selection.contains(movie.id)
				Button {
					if selected { model.selection.remove(movie.id) } else { model.selection.insert(movie.id) }
				} label: {
					HStack {
						Image(systemName: selected ? "checkmark.circle.fill" : "circle").accessibilityHidden(true)
						title(movie).foregroundStyle(.primary)
					}
				}.accessibilityAddTraits(selected ? .isSelected : [])
			}
		}
	}

	@ViewBuilder private func confirmation(_ review: Model.Review) -> some View {
		Section(name) {
			Text("Radarr permanently deletes history and blocklist entries for these movies, even if you keep the files.")
			Text(review.deleteFiles ? "Delete movie folders and their contents. This may be permanent." : "Keep files on disk.")
			Text(review.addImportExclusion ? "Exclude from import lists." : "Import lists may add these movies back.")
		}
		Section("Selected (\(review.ids.count))") {
			ForEach(model.selected) { movie in title(movie) }
		}
		Section {
			if !model.ready { Text("Selection changed. Cancel and refresh before trying again.") }
			Button(role: .destructive) {
				Task { await model.confirm() }
			} label: {
				let count = review.ids.count
				let action = count == 1 ? "Remove 1 Movie" : "Remove \(count) Movies"
				Text(review.deleteFiles ? "\(action) and Delete Files" : action)
			}.disabled(!model.ready)
			Button("Change Choices") { model.cancel() }
		}
	}

	private func title(_ movie: MovieSummary) -> some View {
		VStack(alignment: .leading) {
			Text(movie.displayTitle).font(.headline)
			if let year = movie.releaseYear { Text(String(year)).font(.subheadline) }
		}.privacySensitive().accessibilityElement(children: .combine)
	}
}

struct RemovalResult: View {
	let model: MovieRemoval.Model
	let name: String
	var close: () -> Void = {}

	var body: some View {
		if let request = model.submitted {
			VStack(alignment: .leading, spacing: 10) {
				Text(name).font(.headline).privacySensitive()
				if let removed = model.removed {
					Text("Removed from library: \(removed.count) of \(request.ids.count)")
					ForEach(model.remaining) { movie in
						if request.ids.contains(movie.id) {
							Text("Still in library: \(movie.displayTitle)").privacySensitive()
						} else {
							Text("In library under a new Radarr ID: \(movie.displayTitle)").privacySensitive()
						}
					}
				} else { Text("Library removal not verified.") }
				if request.addImportExclusion {
					if let excluded = model.excluded {
						Text("Import list exclusions: \(excluded.count) of \(request.ids.count)")
					} else { Text("Import list exclusions not verified.") }
				}
				if request.deleteFiles { Text("Check Radarr to verify file deletion.") }
				if model.busy {
					ProgressView("Checking Radarr…")
				} else {
					if model.uncertain {
						Text("Some changes are unconfirmed. Checking again won’t repeat the removal.")
						Button("Check Again") { Task { await model.check() } }.buttonStyle(.bordered)
					}
					Button(model.uncertain ? "Dismiss Result" : "Done") {
						model.dismissResult()
						close()
					}.buttonStyle(.bordered)
				}
			}.frame(maxWidth: .infinity, alignment: .leading)
		}
	}
}
