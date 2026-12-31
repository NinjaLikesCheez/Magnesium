import CommonUI
import RadarrAPI
import SwiftUI

struct ManualReviewSheet: View {
	@Environment(\.dismiss) private var dismiss
	@Bindable var model: ManualReview
	let name: String
	@State private var approval: ReviewedImport?
	@State private var operation: Task<Void, Never>?

	var body: some View {
		NavigationStack {
			Form {
				if !model.current {
					if model.canRefresh {
						Text("Refresh to keep your choices if the files are unchanged, then check matches again.")
						Button("Refresh Draft") {
							approval = nil
							operation = Task { await model.refreshDraft() }
						}
						Text("If the files changed, close this sheet and refresh the preview.")
					} else if !model.busy {
						Text("Close this sheet and refresh the preview before reviewing more files.")
					}
				} else if model.options?.movies.isEmpty == true {
					Text("Add a movie to this library before matching files.")
				} else if let options = model.options {
					Text("Choose one file per movie. Checking matches does not import files.")
					ForEach($model.edits) { $edit in
						ImportEditor(edit: $edit, options: options)
					}
					if model.duplicateMovie { Text("Two files match the same movie. Choose just one.") }
					Button("Check Selected Matches") {
						operation = Task { await model.reprocess() }
					}.disabled(!model.canCheck)
					review
				} else if !model.busy {
					Button("Retry Loading Choices") { Task { await model.load() } }
				}
				if model.busy { ProgressView("Checking with Radarr…") }
				#if !os(iOS)
					if let problem = model.problem { errorCard(problem) }
				#endif
			}
			.disabled(model.busy)
			.privacySensitive()
			.navigationTitle("Manual Import")
			.toolbar { Button("Close") { dismiss() }.disabled(model.busy) }
			.task { await model.load() }
			.confirmationDialog(
				"Import on \(name)?", isPresented: Binding(get: { approval != nil }, set: { if !$0 { approval = nil } }),
				titleVisibility: .visible, presenting: approval
			) { snapshot in
				Button("Import \(snapshot.files.count) Reviewed Files", role: .destructive) {
					operation = Task {
						await model.confirm(snapshot)
						if model.preview.job != nil { dismiss() }
					}
				}
			} message: { snapshot in
				Text(effects(snapshot.mode))
			}
			#if os(iOS)
				.panel(item: $model.problem) { errorCard($0) }
			#endif
		}
		.interactiveDismissDisabled(model.busy)
		.onDisappear { operation?.cancel() }
	}

	private func errorCard(_ problem: ConnectionForm.Model.Problem) -> some View {
		ErrorPanelCard(error: problem) { model.problem = nil }
	}

	private func effects(_ mode: ReviewedImport.Mode) -> String {
		let action = mode == .move ? "Move removes the source file." : "Copy requests a copy or hard link."
		return action + " Radarr may replace existing files, mark downloads complete and delete download folders."
	}

	@ViewBuilder private var review: some View {
		if !model.results.isEmpty {
			Section("Review on \(name)") {
				ForEach(model.results) { row in
					VStack(alignment: .leading) {
						CandidateRow(item: row)
						if let group = row.releaseGroup, !group.isEmpty { Text("Release group: \(group)") }
						if let id = row.movieId, let old = model.approval?.previous[id], old > 0 {
							Label("May replace existing file #\(old)", systemImage: "exclamationmark.triangle")
						}
					}
				}
				if let snapshot = model.approval {
					Picker("Import mode", selection: $model.mode) {
						Text("Copy").tag(ReviewedImport.Mode.copy)
						Text("Move").tag(ReviewedImport.Mode.move)
					}
					Text(effects(model.mode))
					Button("Import Reviewed Files…", role: .destructive) { approval = snapshot }
				} else if !model.busy {
					Text("Resolve or deselect rejected files, then check the matches again.")
				}
			}
		}
	}
}

private struct ImportEditor: View {
	@Binding var edit: ImportEdit
	let options: ImportOptions

	var body: some View {
		Section {
			Toggle(edit.item.relativePath ?? edit.item.path, isOn: $edit.included)
				.disabled((edit.item.movieFileId ?? 0) != 0 || (edit.item.size ?? 0) <= 0)
			if edit.included {
				Picker("Movie", selection: $edit.movieId) {
					Text("Choose movie").tag(0)
					ForEach(options.movies) { movie in
						Text("\(movie.title ?? "Untitled") · \(movie.year.map(String.init) ?? "—") · #\(movie.id)").tag(movie.id)
					}
				}
				Picker("Quality", selection: $edit.qualityId) {
					Text("Choose quality").tag(0)
					ForEach(options.qualities, id: \.id) { quality in
						Text(verbatim: quality.name ?? "").tag(quality.id ?? 0)
					}
				}
				NavigationLink("Languages (\(edit.languages.count))") {
					List(options.languages, id: \.id) { language in
						if let id = language.id {
							Toggle(language.name ?? "", isOn: Binding(get: { edit.languages.contains(id) }, set: { include in
								if include { edit.languages.insert(id) } else { edit.languages.remove(id) }
							}))
						}
					}.navigationTitle("Languages")
				}
				TextField("Release group", text: $edit.releaseGroup)
			}
		}
	}
}
