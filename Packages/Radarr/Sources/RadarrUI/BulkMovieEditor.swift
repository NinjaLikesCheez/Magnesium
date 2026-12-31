import CommonUI
import RadarrAPI
import SwiftUI

struct BulkMovieEditor: View {
	let library: Movies.Model
	let name: String
	@Environment(\.dismiss) private var dismiss
	@State private var draft = BulkMovieEdit.Draft()
	@State private var context: BulkMovieEdit?
	@State private var review: BulkMovieEdit.Review?
	@State private var problem: MovieEdits.Problem?
	@State private var refresh = UUID()
	@State private var saving = false
	@State private var result: MovieEdits.BulkResult?

	var body: some View {
		Form {
			Section {
				LabeledContent("Radarr", value: name).privacySensitive()
				Text("\(review?.context.selected.count ?? library.bulkSelection.count) selected across all filters")
			}
			if saving {
				ProgressView("Checking changes with Radarr…")
			} else if let problem {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Reload Selection") {
					refresh = UUID()
				}
				Section("Check your selection or cancel and select again") {
					ForEach(library.bulkSelection.keys.sorted(), id: \.self) { id in
						Text(library.bulkSelection[id]?.displayTitle ?? "Unavailable").privacySensitive()
						MovieEditError(id: id, edits: library.edits)
					}
				}
			} else if let review {
				BulkSummary(review: review)
				if let result {
					results(review, result: result)
				} else {
					Section {
						Button(draft.move ? "Save and Move Files" : "Save Changes") { save(review) }
							.disabled(!review.entries.allSatisfy { library.edits.canEdit($0.id) })
						Button("Back to Editing") { self.review = nil }
					}
				}
			} else if let context {
				BulkFields(context: context, draft: $draft)
				if let proposal = try? context.review(draft) {
					Button("Review Changes (\(proposal.entries.count))") { review = proposal }
						.disabled(proposal.entries.isEmpty)
				} else {
					Text("Check the tags and destination. Use a different root for moves and edit nested paths individually.")
				}
			} else {
				ProgressView("Checking selected movies…")
			}
		}
		.navigationTitle(result != nil ? "Results" : review == nil ? "Edit Movies" : "Review Changes")
		.toolbar {
			ToolbarItem(placement: .cancellationAction) {
				Button(result == nil ? "Cancel" : "Done") { dismiss() }.disabled(saving)
			}
		}
		.interactiveDismissDisabled(saving)
		.onChange(of: draft.move) { refresh = UUID() }
		.task(id: refresh) {
			guard review == nil else { return }
			context = nil
			problem = nil
			do {
				let fresh = try await library.bulkContext(moving: draft.move)
				guard !Task.isCancelled else { return }
				context = fresh
			} catch {
				guard !Task.isCancelled else { return }
				problem = error as? RadarrError == .validation ? .conflict : .unavailable
			}
		}
	}

	static func accept(_ outcome: MovieEdits.BulkResult, library: Movies.Model) -> MovieEdits.BulkResult? {
		guard outcome.submitted else { return nil }
		library.bulkSelection.removeAll()
		return outcome
	}

	private func save(_ proposal: BulkMovieEdit.Review) {
		guard !saving, result == nil else { return }
		saving = true
		Task {
			let outcome = await library.edits.submitBulk(proposal)
			result = Self.accept(outcome, library: library)
			if result == nil {
				review = nil
				problem = proposal.entries.compactMap { library.edits.problems[$0.id] }.first ?? .conflict
			}
			saving = false
		}
	}

	private func results(_ proposal: BulkMovieEdit.Review, result: MovieEdits.BulkResult) -> some View {
		Section("Verification") {
			ForEach(proposal.entries, id: \.id) { entry in
				VStack(alignment: .leading) {
					Text(entry.original.movie.summary.displayTitle).font(.headline).privacySensitive()
					switch result.outcomes[entry.id] {
					case .confirmed: Text("Confirmed")
					case .locationUnverified: Text("Settings saved. File location unverified.")
					case .stopped: Text("Checking stopped. Change not confirmed.")
					case .pending, nil:
						Text("Not confirmed")
						MovieEditError(id: entry.id, edits: library.edits)
					}
				}
			}
		}
	}
}

private struct BulkFields: View {
	let context: BulkMovieEdit
	@Binding var draft: BulkMovieEdit.Draft

	var body: some View {
		Section("Settings") {
			Picker("Quality profile", selection: $draft.profile) {
				Text("Keep each").tag(nil as Int?)
				ForEach(context.choices.profiles) { Text($0.name).tag(Optional($0.id)) }
			}
			Picker("Monitoring", selection: $draft.monitored) {
				Text("Keep each").tag(nil as Bool?)
				Text("Monitor").tag(Optional(true))
				Text("Stop monitoring").tag(Optional(false))
			}
			Picker("Minimum availability", selection: $draft.availability) {
				Text("Keep each").tag(nil as MovieAvailability?)
				ForEach(MovieAvailability.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
			}
		}.privacySensitive()
		Section("Tags") {
			Picker("Action", selection: $draft.tags) {
				Text("Keep each").tag(nil as BulkMovieEdit.Tags?)
				ForEach(BulkMovieEdit.Tags.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Optional($0)) }
			}
			if draft.tags != nil {
				ForEach(context.choices.tags) { tag in
					Toggle(tag.label, isOn: Binding(get: { draft.tagIDs.contains(tag.id) }, set: { selected in
						if selected { draft.tagIDs.insert(tag.id) } else { draft.tagIDs.remove(tag.id) }
					}))
				}
				if draft.tags == .replace && draft.tagIDs.isEmpty { Text("This removes all tags.") }
			}
		}.privacySensitive()
		Section("Destination") {
			Picker("Root folder", selection: $draft.root) {
				Text("Keep each").tag(nil as Int?)
				ForEach(context.roots.filter(\.accessible)) { Text($0.path).tag(Optional($0.id)) }
			}.onChange(of: draft.root) { draft.move = false }
			if draft.root != nil {
				Toggle("Move files on Radarr", isOn: $draft.move)
				Text(draft.move ? "Radarr will move folders using its naming rules." : "Only paths change. Files stay in place.")
			}
		}.privacySensitive()
	}
}

private struct BulkSummary: View {
	let review: BulkMovieEdit.Review
	private var draft: BulkMovieEdit.Draft { review.draft }
	private var tags: String {
		guard let mode = draft.tags else { return "Unchanged" }
		let names = review.context.choices.tags.filter { draft.tagIDs.contains($0.id) }.map(\.label)
		return names.isEmpty ? "Remove all tags" : "\(mode.rawValue.capitalized): \(names.joined(separator: ", "))"
	}

	var body: some View {
		Section("\(review.entries.count) affected") {
			let profile = review.context.choices.profiles.first { $0.id == draft.profile }
			LabeledContent("Quality profile", value: profile?.name ?? "Unchanged")
			LabeledContent("Monitoring", value: draft.monitored.map { $0 ? "On" : "Off" } ?? "Unchanged")
			LabeledContent("Availability", value: draft.availability?.label ?? "Unchanged")
			LabeledContent("Tags", value: tags)
			LabeledContent("Root folder", value: review.root ?? "Unchanged")
			if draft.move {
				Text("Radarr will move entire folders, including other files. Moves can fail after saving.")
			} else if draft.root != nil {
				Text("Files stay in place. Radarr may report them missing.")
			} else { Text("Files will not be moved.") }
		}.privacySensitive()
		Section("Affected movies") {
			ForEach(review.entries, id: \.id) { entry in
				VStack(alignment: .leading) {
					Text(entry.original.movie.summary.displayTitle).font(.headline)
					if entry.changesPath {
						Text("From: \(entry.original.path)")
						Text("To: \(entry.path)")
					}
				}
			}
		}.privacySensitive()
	}
}
