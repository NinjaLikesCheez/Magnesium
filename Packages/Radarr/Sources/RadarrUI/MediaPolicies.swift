import CommonUI
import RadarrAPI
import SwiftUI

struct MediaPolicies: View {
	@State private var models: [Model]
	let name: String

	init(session: RadarrSession, name: String) {
		_models = State(initialValue: MediaPolicy.Kind.allCases.map { Model(session: session, kind: $0) })
		self.name = name
	}

	var body: some View {
		List {
			Section {
				ForEach(models, id: \.kind) { model in
					NavigationLink {
						MediaPolicyEditor(model: model, name: name)
					} label: {
						Label(model.kind.title, systemImage: model.kind.symbol)
					}.disabled(!model.current)
				}
			} header: { Text(verbatim: name).privacySensitive() } footer: {
				Text("These settings belong to the Radarr server, not this device.")
			}
		}
		.navigationTitle("Media Policies")
	}
}

private extension MediaPolicy.Kind {
	var title: String {
		switch self {
		case .naming: "Movie Naming"
		case .management: "Media Management"
		case .web: "Web Display"
		}
	}

	var symbol: String {
		switch self {
		case .naming: "character.cursor.ibeam"
		case .management: "folder"
		case .web: "globe"
		}
	}

	var impact: String {
		switch self {
		case .naming:
			"Radarr will use these rules for future imports and organize requests. Saving won’t rename existing files."
		case .management:
			"These rules affect future file operations, permissions and scheduled cleanup. "
				+ "Cleanup can permanently delete files in the recycle folder. Saving won’t run cleanup or a rescan."
		case .web:
			"Changes apply to everyone using Radarr’s web interface. They won’t change Magnesium’s language, "
				+ "tabs or library filters."
		}
	}
}

struct MediaPolicyEditor: View {
	let model: MediaPolicies.Model
	let name: String
	@State private var confirmation: UUID?

	var body: some View {
		Form {
			if model.current {
				Section {
					Text(verbatim: name).font(.headline)
					if model.busy { ProgressView("Checking Radarr…") }
					if model.saved { Label("Saved and verified", systemImage: "checkmark.circle") }
					if let problem = model.problem, !model.busy { errorCard(problem) }
				} footer: { Text(model.kind.impact) }
				if model.snapshot != nil {
					Group {
						switch model.kind {
						case .naming: naming
						case .management: management
						case .web: web
						}
					}.disabled(!model.editable)
					if let message = model.invalid {
						Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
					}
					if model.problem == nil {
						Button(model.dirty ? "Discard Edits and Reload" : "Reload Settings") {
							Task { await model.reload() }
						}.disabled(model.busy)
					}
				}
			}
		}
		.privacySensitive()
		.navigationTitle(model.kind.title)
		.toolbar {
			Button("Save") { confirmation = model.review }
				.disabled(!model.canSave)
				.confirmationDialog("Save \(model.kind.title) on \(name)?", isPresented: Binding(
					get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
				), titleVisibility: .visible, presenting: confirmation) { token in
					Button("Save on Radarr") { Task { await model.save(review: token) } }
				} message: { _ in Text(([model.kind.impact] + model.risks).joined(separator: "\n")) }
		}
		.task { if !model.dirty && !model.saved { await model.reload() } }
	}

	@ViewBuilder private func errorCard(_ problem: MediaPolicies.Model.Problem) -> some View {
		if problem == .example {
			ErrorPanelCard(error: problem, primaryButtonTitle: "Retry Examples") { Task { await model.preview() } }
		} else if problem == .uncertain {
			ErrorPanelCard(error: problem, primaryButtonTitle: "Check Again") { Task { await model.reload() } }
			Button("Dismiss Save Status") { model.dismissStatus() }
		} else {
			ErrorPanelCard(error: problem, primaryButtonTitle: model.dirty ? "Discard Edits and Reload" : "Reload") {
				Task { await model.reload() }
			}
		}
	}

	func binding(_ field: MediaPolicy.Field) -> Binding<String> {
		let editor = model.editor
		return Binding(get: { editor == model.editor && model.current ? model.value(field) : "" }, set: {
			if editor == model.editor { model.edit(field, $0) }
		})
	}

	func toggle(_ label: String, _ field: MediaPolicy.Field) -> some View {
		let text = binding(field)
		return Toggle(label, isOn: Binding(get: { text.wrappedValue == "true" }, set: { text.wrappedValue = String($0) }))
	}

	func input(_ label: String, _ field: MediaPolicy.Field) -> some View {
		VStack(alignment: .leading) {
			Text(label).font(.subheadline).foregroundStyle(.secondary)
			TextField(label, text: binding(field), axis: .vertical)
				.autocorrectionDisabled()
				#if os(iOS) || os(visionOS)
					.textInputAutocapitalization(.never)
				#endif
		}
	}

	func choice(
		_ label: String, _ field: MediaPolicy.Field, _ options: [String]? = nil, labels: [String: String] = [:]
	) -> some View {
		let values = options ?? field.choices ?? []
		let current = model.value(field)
		return Picker(label, selection: binding(field)) {
			if !values.contains(current) { Text("Other (\(current))").tag(current) }
			ForEach(values, id: \.self) { value in Text(labels[value] ?? value).tag(value) }
		}
	}
}
