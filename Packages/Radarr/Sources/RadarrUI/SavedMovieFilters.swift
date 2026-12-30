import CommonUI
import RadarrAPI
import SwiftUI

struct SavedMovieFilters: View {
	let library: Movies.Model
	let name: String
	@Environment(\.dismiss) private var dismiss
	@State private var draft: FilterDraft?
	@State private var retry = UUID()
	private var model: Model { library.saved }

	var body: some View {
		@Bindable var filters = model
		NavigationStack {
			Group {
				if let draft {
					MovieFilterEditor(library: library, name: name, draft: draft) { applied in
						if applied { dismiss() } else { self.draft = nil }
					}.id(draft.id)
				} else {
					list
				}
			}
			#if os(iOS)
				.panel(item: $filters.problem) { errorCard($0) }
			#else
				.safeAreaInset(edge: .bottom) {
					if let problem = model.problem { errorCard(problem) }
				}
			#endif
		}
		.interactiveDismissDisabled(model.saving)
		.task(id: retry) { await model.refresh() }
	}

	private func errorCard(_ problem: Model.Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: problem == .load ? "Retry" : "Done") {
			model.problem = nil
			if problem == .load { retry = UUID() }
		}
	}

	private var list: some View {
		List {
			if model.loading {
				ProgressView("Loading filters")
			} else if model.unsupported {
				Text(Model.Problem.unsupported.subtitle)
			} else if model.stale {
				Button(model.items == nil ? "Filters unavailable. Retry" : "Showing cached filters. Retry") { retry = UUID() }
			}
			if !model.unsupported, let items = model.items {
				Section {
					if items.isEmpty { Text("No saved movie filters").foregroundStyle(.secondary) }
					ForEach(items) { item in
						Button {
							draft = FilterDraft(item)
						} label: {
							VStack(alignment: .leading, spacing: 4) {
								Text(item.label.isEmpty ? "Unnamed Filter" : item.label).font(.headline)
								if !item.supported { Text("Unsupported rules").foregroundStyle(.secondary) }
								if model.active == item { Label("Applied", systemImage: "checkmark") }
							}
						}
					}
					Button("New Filter", systemImage: "plus") { draft = FilterDraft(nil) }
						.disabled(model.stale || model.loading)
				} header: {
					Text("Saved on \(name)")
				} footer: {
					Text("Open a filter to preview, apply or edit it. Sort order and layout stay on this device.")
				}
			}
			if model.active != nil {
				Button("Use Local Filter") { model.apply(nil); dismiss() }
			}
		}
		.navigationTitle("Saved Filters")
		.refreshable { await model.refresh() }
		.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
	}
}

private struct MovieFilterEditor: View {
	let library: Movies.Model
	let name: String
	@State var draft: FilterDraft
	let finish: (Bool) -> Void
	@State private var deleting = false
	@State private var preview: [MovieSummary]?
	@State private var previewKey: PreviewKey?
	private var model: SavedMovieFilters.Model { library.saved }

	private struct PreviewKey: Equatable {
		let rules: [MovieRule]?
		let revision: UUID
	}

	var body: some View {
		let key = PreviewKey(rules: draft.rules, revision: library.revision)
		Form {
			if model.saving { ProgressView("Updating filters") }
			if model.loading {
				ProgressView("Loading filters")
			} else if model.unsupported {
				Text(SavedMovieFilters.Model.Problem.unsupported.subtitle)
			} else if model.stale {
				Button("Refresh Filters") { Task { await model.refresh() } }
			} else if let original = draft.original, model.items?.contains(original) != true {
				Text("This filter changed or was removed. Close the editor to see current filters.")
			}
			if model.blockedDraft == draft.id { Text("Close this editor to review the server’s filters.") }
			if draft.original?.supported == false {
				Text(draft.name)
				Text("This filter uses rules Magnesium can’t preview or change safely. Edit it in Radarr.")
			} else {
				fields
				previewSection(key)
				if let original = draft.original, draft.name == original.label, key.rules == original.filters {
					Button("Apply Filter") {
						if model.apply(original) { finish(true) }
					}
					.disabled(!model.canApply(original))
				}
				if draft.original == nil || draft.name != draft.original?.label || key.rules != draft.original?.filters {
					Button("Save and Apply on \(name)") { change(deleting: false) }
						.disabled(!model.canChange(draft) || previewKey != key || model.loading)
				}
			}
			if let original = draft.original {
				Button("Delete Filter", role: .destructive) { deleting = true }
					.disabled(!model.canChange(draft, deleting: true) || model.loading)
					.confirmationDialog(
						"Delete “\(original.label)” from \(name)?", isPresented: $deleting, titleVisibility: .visible
					) {
						Button("Delete Filter", role: .destructive) { change(deleting: true) }
					} message: {
						Text("Removes this filter for everyone on this server. Movies and files are not changed.")
					}
			}
		}
		.disabled(model.saving)
		.navigationTitle(draft.original == nil ? "New Filter" : "Movie Filter")
		.toolbar {
			ToolbarItem(placement: .cancellationAction) { Button("Cancel") { finish(false) }.disabled(model.saving) }
		}
		.task(id: key) {
			guard let movies = library.movies, let rules = key.rules,
				let rows = try? await MovieChoices().visible(movies, search: "", rules: rules), !Task.isCancelled else { return }
			preview = rows
			previewKey = key
		}
	}

	private func change(deleting: Bool) {
		Task {
			if await model.change(draft, deleting: deleting) { finish(!deleting) }
		}
	}

	@ViewBuilder private var fields: some View {
		Section("Saved on \(name)") {
			TextField("Filter name", text: $draft.name)
			if draft.conflicts(with: model.items ?? []) { Text("Choose a different name. This one is in use.") }
		}
		ForEach($draft.rows) { $row in
			Section("Match all rules") {
				MovieRuleFields(row: $row)
				Button("Remove Rule", role: .destructive) { [id = row.id] in draft.rows.removeAll { $0.id == id } }
					.disabled(draft.rows.count == 1)
			}
		}
		Button("Add Rule", systemImage: "plus") { draft.rows.append(.init()) }
	}

	private func previewSection(_ key: PreviewKey) -> some View {
		Section("Library Preview") {
			if library.isStale { Text("Using cached movies") }
			if key.rules == nil {
				Text("Complete each rule to preview matches.")
			} else if library.movies == nil {
				Text("Refresh Movies to preview this filter.")
			} else if previewKey == key, let preview {
				LabeledContent("Matching movies", value: preview.count.formatted())
				ForEach(preview.prefix(3)) { Text($0.displayTitle).foregroundStyle(.secondary) }
			} else {
				ProgressView("Finding matches")
			}
		}
	}
}

private struct MovieRuleFields: View {
	@Binding var row: FilterDraft.Row

	var body: some View {
		Picker("Field", selection: Binding(get: { row.field }, set: { row = .init(field: $0) })) {
			Text("Monitored").tag(MovieRule.Field.monitored)
			Text("Available").tag(MovieRule.Field.isAvailable)
			Text("Title").tag(MovieRule.Field.title)
			Text("Original Title").tag(MovieRule.Field.originalTitle)
			Text("Year").tag(MovieRule.Field.year)
		}
		Picker("Comparison", selection: $row.comparison) {
			ForEach(row.field.comparisons, id: \.self) { Text(label($0)).tag($0) }
		}
		switch row.field {
		case .monitored, .isAvailable:
			Picker("Value", selection: $row.input) { Text("Yes").tag("true"); Text("No").tag("false") }
		case .year: TextField("Year (1–9999)", text: $row.input)
		case .title, .originalTitle: TextField("Title text", text: $row.input)
		}
	}

	private func label(_ comparison: MovieRule.Comparison) -> String {
		switch comparison {
		case .equal: "Is"
		case .notEqual: "Is not"
		case .contains: "Contains"
		case .notContains: "Does not contain"
		case .startsWith: "Starts with"
		case .endsWith: "Ends with"
		case .greaterThan: "After"
		case .greaterThanOrEqual: "On or after"
		case .lessThan: "Before"
		case .lessThanOrEqual: "On or before"
		}
	}
}
