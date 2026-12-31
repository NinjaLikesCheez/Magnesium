import CommonArrUI
import CommonUI
import RadarrAPI
import SwiftUI

struct ProviderChecks: View {
	let session: RadarrSession
	let name: String

	var body: some View {
		List {
			Section {
				ForEach(ProviderKind.allCases, id: \.self) { kind in
					NavigationLink(kind.title) {
						Editor(session: session, kind: kind, name: name)
					}
				}
			} header: {
				Text(verbatim: name).privacySensitive()
			} footer: {
				Text("Test existing providers without saving changes. Tests can contact services and send notifications.")
			}
		}
		.navigationTitle("Provider Tests")
	}

	private struct Editor: View {
		@State private var model: Model
		let name: String

		init(session: RadarrSession, kind: ProviderKind, name: String) {
			_model = State(initialValue: Model(session: session, kind: kind))
			self.name = name
		}

		var body: some View {
			Form {
				if model.generation == model.session.generation {
					Text(verbatim: name).font(.headline).privacySensitive()
					if model.busy { ProgressView("Checking providers") }
					if let problem = model.problem {
						ErrorPanelCard(error: problem, primaryButtonTitle: "Refresh and discard edits") {
							Task { await model.load() }
						}
					} else if !model.current && !model.busy {
						Button("Refresh outdated providers and discard edits") { Task { await model.load() } }
					}
					if let result = model.result, model.current { Text(result).font(.headline) }
					if model.rows.isEmpty {
						if model.ready { Text("No providers configured") }
					} else {
						controls.disabled(!model.ready)
					}
				}
			}
			.navigationTitle(model.kind.title)
			.task { await model.load() }
			.onDisappear { model.invalidate() }
		}

		@ViewBuilder private var controls: some View {
			Section {
				Picker("Provider", selection: Binding(get: { model.original?.id }, set: { model.select($0) })) {
					Text("Choose a provider").tag(nil as Int?)
					ForEach(model.rows, id: \.id) { row in
						Text(verbatim: row.name).tag(Optional(row.id))
					}
				}.privacySensitive()
				Button("Test All Enabled Providers") { Task { await model.run(.all) } }
					.disabled(model.session.adminWrite != nil)
			} footer: {
				Text("Test All uses saved settings. Tests can send notifications. Switching providers discards edits.")
			}
			if let draft = model.draft {
				Section("Test Configuration") {
					Fields(model: model, draft: draft, name: name)
				}.id(model.selection)
				Section {
					Button("Test Without Saving") { Task { await model.run(.test) } }.disabled(!model.canTest)
				} footer: {
					if !model.canTest && !model.busy {
						Text("Check required or unsupported fields. Replace saved credentials when changing connection details.")
					}
				}
			}
		}

	}

	struct Fields: View {
		@Environment(\.openURL) private var openURL
		@Bindable var model: Model
		let draft: ProviderResource
		let name: String

		var body: some View {
			Toggle("Advanced", isOn: $model.advanced)
			ForEach(model.visible, id: \.name) { field in
				input(field, draft: draft)
			}
		}

		@ViewBuilder private func input(_ field: ProviderField, draft: ProviderResource) -> some View {
			let value = draft.fields.first { $0["name"] == .text(field.name) }?["value"] ?? .null
			if field.kind == "oauth" {
				Button("Authorize in Radarr") { model.authorizing = true }
					.confirmationDialog("Open \(name) in your browser?", isPresented: $model.authorizing, titleVisibility: .visible) {
						if let url = model.authorizationURL {
							Button("Open Radarr") {
								guard model.ready else { return }
								model.invalidate()
								openURL(url)
							}
						}
						Button("Cancel", role: .cancel) {}
					} message: { Text("No edits are transferred. Reopen this screen after authorizing.") }
			} else if !field.supported {
				Text("\(field.title) · Edit in Radarr").foregroundStyle(.secondary)
			} else if field.sensitive {
				ProviderSecretInput(field.title, stored: field.populated, edit: Binding(
					get: { model.secret(for: field) }, set: { model.edit(field, secret: $0) }))
			} else if field.kind == "checkbox" {
				Toggle(field.title, isOn: Binding(get: { value == .flag(true) }, set: { model.set(field, .flag($0)) }))
			} else if field.isChoice {
				choices(field, value: value, draft: draft)
			} else {
				ProviderTextInput(field.title, text: Binding(get: {
					field.kind == "tag" ? value.items.map(\.string).joined(separator: ",") : value.string
				}, set: { text in
					if field.kind == "tag" {
						model.setTags(field, text: text)
					} else if field.kind == "number", let number = Int(text) {
						model.set(field, .integer(number))
					} else {
						model.set(field, .text(text))
					}
				}))
			}
		}

		@ViewBuilder private func choices(_ field: ProviderField, value: FilterValue, draft: ProviderResource) -> some View {
			let dynamic = draft.supportsCategories && field.name == "categories" && model.kind == .indexer
			if dynamic {
				Button("Load Categories") { Task { await model.run(.categories) } }.disabled(!model.canTest)
				let unavailable = value.items.filter { id in !model.options.contains { $0["value"] == id } }
				if !unavailable.isEmpty {
					Text("Selected IDs outside loaded choices: \(unavailable.map(\.string).joined(separator: ", "))")
					if !model.options.isEmpty {
						Button("Remove Unlisted Categories") {
							model.set(field, .list(value.items.filter { !unavailable.contains($0) }))
						}
					}
				}
			}
			let rows = model.choices(for: field)
			let chosen = rows.indices.filter { rows[$0]["value"] == value || value.items.contains(rows[$0]["value"]) }
			ProviderChoices(field.title, labels: rows.map { $0["name"].string }, selected: Set(chosen)) { index in
				model.choose(field, at: index)
			}
		}
	}
}

extension ProviderKind {
	var title: String {
		switch self {
		case .indexer: "Indexers"
		case .downloadclient: "Download Clients"
		case .notification: "Connect"
		}
	}
}
