import CommonUI
import RadarrAPI
import SwiftUI

struct MovieFiles: View {
	@Environment(\.dismiss) private var dismiss
	@Bindable var model: Model
	let name: String

	var body: some View {
		NavigationStack {
			Form {
				#if !os(iOS)
					if let problem = model.problem { errorCard(problem) }
				#endif
				Section(name) {
					Text(model.movie.displayTitle).font(.headline).privacySensitive()
					Text(model.monitoring).foregroundStyle(.secondary)
				}
				if model.busy {
					ProgressView("Checking files with Radarr…")
				} else if !model.outcomes.isEmpty {
					results
				} else if let review = model.review {
					confirmation(review)
				} else if let draft = Binding($model.draft), let options = model.options {
					editor(draft, options)
				} else {
					choices
				}
			}
			.navigationTitle(model.review == nil ? "Movie Files" : "Review Deletion")
			.toolbar {
				Button(model.outcomes.isEmpty ? "Cancel" : "Done") { dismiss() }.disabled(model.busy)
			}
			.task { await model.loadOptions() }
			#if os(iOS)
				.panel(item: $model.problem) { errorCard($0) }
			#endif
		}
		.interactiveDismissDisabled(model.busy)
	}

	private func errorCard(_ problem: Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: "Close") { model.problem = nil }
	}

	@ViewBuilder private var choices: some View {
		if model.loading {
			ProgressView("Loading file options…")
		} else if model.options == nil {
			Button("Editing options unavailable. Retry") { Task { await model.loadOptions() } }
		}
		ForEach(model.files, id: \.id) { file in
			if let id = file.id {
				Section {
					fileLabel(file)
					if file.indexerFlags == nil {
						Text("Editing unavailable for this file").foregroundStyle(.secondary)
					} else {
						Button("Edit Metadata") { model.edit(id) }
							.disabled(model.options == nil || !model.selection.isEmpty)
					}
					Toggle("Select for deletion", isOn: membership($model.selection, id))
						.accessibilityLabel("Select file \(id) for deletion")
				}
			}
		}
		Button("Review Deletion (\(model.selection.count))") { model.reviewDeletion() }
			.disabled(model.selection.isEmpty)
	}

	private func membership(_ ids: Binding<Set<Int>>, _ id: Int) -> Binding<Bool> {
		Binding(get: { ids.wrappedValue.contains(id) }, set: { selected in
			if selected { ids.wrappedValue.insert(id) } else { ids.wrappedValue.remove(id) }
		})
	}

	private func fileLabel(_ file: MovieFile) -> some View {
		VStack(alignment: .leading) {
			Text(verbatim: file.relativePath ?? file.path ?? "File \(file.id ?? 0)").privacySensitive()
			Text([file.quality?.quality?.name, file.edition].compactMap { $0 }.joined(separator: " · "))
				.font(.subheadline).foregroundStyle(.secondary)
		}.accessibilityElement(children: .combine)
	}

	@ViewBuilder private func editor(_ draft: Binding<FileCorrection>, _ options: FileOptions) -> some View {
		Section("File metadata") {
			fileLabel(draft.wrappedValue.original)
			Picker("Quality", selection: draft.quality) {
				if !options.qualities.contains(where: { $0.id == draft.wrappedValue.quality }) {
					Text("Choose quality").tag(draft.wrappedValue.quality)
				}
				ForEach(options.qualities, id: \.id) { quality in
					Text(quality.name ?? "").tag(quality.id ?? 0)
				}
			}
			TextField("Edition", text: draft.edition)
		}
		Section {
			Button("Save Metadata") { Task { await model.save() } }.disabled(!draft.wrappedValue.valid(options))
			Button("Discard Changes") { model.draft = nil }
		}
		Section("Languages · Choose at least one") {
			ForEach(options.languages, id: \.id) { language in
				if let id = language.id { Toggle(language.name ?? "", isOn: membership(draft.languages, id)) }
			}
			ForEach(draft.wrappedValue.languages.subtracting(options.languages.compactMap(\.id)).sorted(), id: \.self) { id in
				Button("Remove unsupported language (\(id))") { draft.wrappedValue.languages.remove(id) }
			}
		}
	}

	@ViewBuilder private func confirmation(_ ids: Set<Int>) -> some View {
		Section("Selected files") {
			ForEach(model.files, id: \.id) { file in
				if ids.contains(file.id ?? 0) { fileLabel(file) }
			}
		}
		Section {
			Text("Radarr will delete the selected files from disk. This may be permanent. The movie stays in your library.")
			Text(model.deletionWarning)
			Text("Server settings may unmonitor the movie after deletion. If monitored, it may download again.")
			Button(ids.count == 1 ? "Delete File" : "Delete \(ids.count) Files", role: .destructive) {
				Task { await model.confirmDeletion() }
			}
			Button("Change Selection") { model.cancelReview() }
		}
	}

	@ViewBuilder private var results: some View {
		Section("Current file status") {
			ForEach(model.files, id: \.id) { file in
				if let outcome = model.outcomes[file.id ?? 0] {
					VStack(alignment: .leading) {
						Text(verbatim: file.relativePath ?? file.path ?? "File \(file.id ?? 0)").privacySensitive()
						Text(outcome.rawValue).font(.headline)
					}
				}
			}
			Button("Check Again") { Task { await model.check() } }
		}
	}
}
