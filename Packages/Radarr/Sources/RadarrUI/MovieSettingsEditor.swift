import CommonUI
import RadarrAPI
import SwiftUI

struct MovieSettingsEditor: View {
	let session: RadarrSession
	let edits: MovieEdits
	let id: Int
	let name: String
	@State private var settings: MovieSettings?
	@State private var problem: MovieEdits.Problem?
	@State private var refresh = UUID()
	@State private var dismissWarning = false
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		Form {
			Section {
				LabeledContent("Radarr", value: name)
				if let movie = (edits.pending[id]?.original ?? settings)?.movie {
					Text(movie.summary.displayTitle).font(.headline)
				}
			}.privacySensitive()
			if edits.saving.contains(id) {
				ProgressView("Checking Radarr…")
			} else if edits.problems[id] != nil {
				MovieEditError(id: id, edits: edits)
				if let review = edits.pending[id] {
					SettingsSummary(review: review)
					Button("Stop checking…") { dismissWarning = true }
						.confirmationDialog("Stop checking this change?", isPresented: $dismissWarning) {
							Button("Stop checking", role: .destructive) { edits.stopChecking(id) }
						} message: {
							Text("This only dismisses local tracking. Radarr may still finish the change.")
						}
				}
			} else if let problem {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Reload Settings") { refresh = UUID() }
			} else if let settings {
				SettingsFields(settings: settings) { review in
					Task {
						await edits.submit(review)
						if session.edits === edits, edits.problems[id] == nil, !edits.saving.contains(id) { dismiss() }
					}
				}
			} else {
				ProgressView("Loading settings…")
			}
		}
		.navigationTitle("Edit Movie")
		.task(id: refresh) {
			guard session.edits === edits else { return }
			problem = nil
			settings = nil
			do {
				let result = try await session.withClient { [id] in try await $0.movieSettings(id) }
				guard session.edits === edits, !Task.isCancelled else { return }
				settings = result
			} catch {
				guard session.edits === edits, !Task.isCancelled else { return }
				problem = error as? RadarrError == .validation ? .unsupported : .unavailable
			}
		}
		.onChange(of: edits.problems[id]) { old, new in
			if old != nil, new == nil { refresh = UUID() }
		}
	}
}

private struct SettingsFields: View {
	let settings: MovieSettings
	let submit: (MovieSettings.Review) -> Void
	@State private var draft: MovieSettings.Draft
	@State private var review: MovieSettings.Review?

	init(settings: MovieSettings, submit: @escaping (MovieSettings.Review) -> Void) {
		self.settings = settings
		self.submit = submit
		_draft = State(initialValue: settings.draft)
	}

	var body: some View {
		if let review {
			SettingsSummary(review: review)
			Section {
				Button(review.draft.move ? "Save and Move Folder" : review.changesPath ? "Save Without Moving" : "Save") {
					submit(review)
				}
				Button("Back to Editing") { self.review = nil }
			}
		} else {
			Section("Settings") {
				Picker("Quality profile", selection: $draft.profile) {
					ForEach(settings.choices.profiles) { Text($0.name).tag($0.id) }
				}
				Picker("Minimum availability", selection: $draft.availability) {
					ForEach(MovieAvailability.allCases, id: \.self) { Text($0.label).tag($0) }
				}
			}
			Section("Tags") {
				if settings.choices.tags.isEmpty { Text("No tags configured").foregroundStyle(.secondary) }
				ForEach(settings.choices.tags) { tag in
					Toggle(tag.label, isOn: Binding(get: { draft.tags.contains(tag.id) }, set: { selected in
						if selected { draft.tags.insert(tag.id) } else { draft.tags.remove(tag.id) }
					}))
				}
			}.privacySensitive()
			Section("Destination") {
				LabeledContent("Current path", value: settings.path)
				let roots = settings.roots.filter(\.accessible)
				if roots.isEmpty {
					Text("No accessible root folders").foregroundStyle(.secondary)
				} else {
					Picker("Root folder", selection: $draft.root) {
						Text("Keep current path").tag(nil as Int?)
						ForEach(roots) { Text($0.path).tag(Optional($0.id)) }
					}.onChange(of: draft.root) { draft.move = false }
				}
				if let target = settings.destination(draft.root) {
					if target != settings.path {
						LabeledContent("Proposed path", value: target)
						Picker("Files", selection: $draft.move) {
							Text("Change path only").tag(false)
							if settings.movie.metadata.movieFile != nil { Text("Move folder and files").tag(true) }
						}
					}
				} else { Text("Unsupported movie folder name") }
			}.privacySensitive()
			Button("Review Changes") { review = settings.review(draft) }.disabled(settings.review(draft) == nil)
		}
	}
}

private struct SettingsSummary: View {
	let review: MovieSettings.Review

	var body: some View {
		let choices = review.original.choices
		let tags = choices.tags.filter { review.draft.tags.contains($0.id) }.map(\.label)
		Section("Review settings") {
			if let profile = choices.profiles.first(where: { $0.id == review.draft.profile }) {
				LabeledContent("Quality profile", value: profile.name)
			}
			LabeledContent("Minimum availability", value: review.draft.availability.label)
			LabeledContent("Tags", value: tags.isEmpty ? "None" : tags.joined(separator: ", "))
		}.privacySensitive()
		Section("Server folder") {
			LabeledContent("Current path", value: review.original.path)
			if review.changesPath {
				LabeledContent("Proposed path", value: review.path)
				if review.draft.move {
					Text("Radarr will move the entire folder, including other files. The move can fail after saving.")
				} else {
					Text("Only the library path changes. Files stay where they are and Radarr may report them missing.")
				}
			} else { Text("No path change or file move.") }
		}.privacySensitive()
	}
}
