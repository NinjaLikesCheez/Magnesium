import CommonArrUI
import CommonUI
import RadarrAPI
import SwiftUI

struct ProviderManagement: View {
	let session: RadarrSession
	let name: String

	var body: some View {
		List {
			Section {
				ForEach(ProviderKind.allCases, id: \.self) { kind in
					NavigationLink(kind.title) { Editor(session: session, kind: kind, name: name) }
				}
			} header: { Text(verbatim: name).privacySensitive() }
			NavigationLink("Provider Tests") { ProviderChecks(session: session, name: name) }
		}
		.navigationTitle("Connected Services")
	}

	struct Editor: View {
		@State var model: Model
		let name: String
		var checks: ProviderChecks.Model { model.checks }
		var kind: ProviderKind { model.kind }

		init(session: RadarrSession, kind: ProviderKind, name: String) {
			_model = State(initialValue: Model(session: session, kind: kind))
			self.name = name
		}

		var body: some View {
			Form {
				if checks.generation == model.session.generation {
					Text(verbatim: name).font(.headline).privacySensitive()
					status
					if let review = model.review {
						summary(review)
					} else if model.current {
						controls.disabled(!model.ready)
					}
				}
			}
			.navigationTitle(kind.title)
			.task { await model.load() }
			.onDisappear { model.invalidate() }
		}

		@ViewBuilder private var status: some View {
			if model.busy || checks.busy {
				ProgressView("Checking settings")
			} else if let problem = model.problem {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Refresh and discard edits") { Task { await model.load() } }
			} else if let problem = checks.problem {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Refresh and discard edits") { Task { await model.load() } }
			} else if !model.current {
				Button("Refresh outdated settings and discard edits") { Task { await model.load() } }
			}
			if let result = model.result { Text(result).font(.headline) }
			ForEach(model.unmatched, id: \.id) { row in
				LabeledContent("Not confirmed", value: row.name).privacySensitive()
			}
			if let result = checks.result, model.current { Text(result).font(.headline) }
			if let command = model.command {
				LabeledContent("RSS sync #\(command.id)", value: command.state)
				if command.active || model.problem == .status {
					Button("Check RSS Status") { Task { await model.checkStatus() } }.disabled(model.busy)
				}
			}
		}

		@ViewBuilder private var controls: some View {
			Section {
				Picker("Action", selection: Binding(get: { model.mode }, set: { model.switchMode($0) })) {
					ForEach(Mode.allCases, id: \.self) { mode in
						if kind != .notification || mode == .edit || mode == .add { Text(mode.rawValue).tag(mode) }
					}
				}
				if model.mode == .edit {
					if checks.rows.isEmpty {
						Text("No providers configured. Choose Add to get started.")
					} else {
						Picker("Provider", selection: Binding(get: { checks.original?.id }, set: { checks.select($0) })) {
							Text("Choose a provider").tag(nil as Int?)
							ForEach(checks.rows, id: \.id) { row in Text(verbatim: row.name).tag(Optional(row.id)) }
						}.privacySensitive()
					}
				} else if model.mode == .add {
					if model.templates.isEmpty { Text("No supported templates available") }
					Menu("Choose Template") {
						ForEach(model.templates.indices, id: \.self) { index in
							let template = model.templates[index]
							Button(template["implementation"].string) { checks.create(from: template) }
						}
					}.disabled(model.templates.isEmpty)
				}
			} footer: { Text("Switching action or provider discards unsaved edits.") }
			switch model.mode {
			case .globals: globals
			case .bulk: bulkControls
			case .edit, .add:
				if let draft = checks.draft { provider(draft) }
			}
			Section {
				if kind == .indexer { reviewButton(.sync) }
				Button("Refresh and discard edits") { Task { await model.load() } }
			}
		}

		@ViewBuilder private func provider(_ draft: ProviderResource) -> some View {
			let selection = checks.selection
			Section(draft["implementation"].string) {
				ProviderTextInput("Name", text: Binding(get: { draft.name }, set: {
					if selection == checks.selection { checks.change("name", .text($0)) }
				}))
				if kind != .notification {
					LabeledContent("Protocol", value: draft["protocol"].string)
					priority(draft["priority"]) { checks.change("priority", $0) }
				}
				ForEach(kind.switches, id: \.self) { key in
					if draft.supports(key, kind: kind) {
						Toggle(label(key), isOn: Binding(get: { draft[key] == .flag(true) }, set: {
							if selection == checks.selection { checks.change(key, .flag($0)) }
						}))
					} else if kind == .indexer {
						LabeledContent(label(key), value: "Unsupported")
					}
				}
				tags(draft["tags"]) { if checks.selection == selection { checks.change("tags", $0) } }
				policy
			}.id(selection)
			Section("Connection") {
				ProviderChecks.Fields(model: checks, draft: draft, name: name)
			}.id("fields-" + selection.uuidString)
			Section {
				if !checks.canTest {
					Text("Check required fields. Replace saved credentials when changing connection details.")
				} else if !draft.validCategories {
					Text("Choose at least one category. Remove duplicate categories before continuing.")
				} else if !draft.validSettings(for: kind) || checks.rows.contains(where: {
					$0.id != draft.id && $0.name.caseInsensitiveCompare(draft.name) == .orderedSame
				}) {
					Text("Enter a unique name and check the provider settings.")
				}
				reviewButton(.test)
				reviewButton(.save)
				if draft.id > 0 { reviewButton(.remove) }
			}
		}

		func reviewButton(_ action: Action) -> some View {
			Button("Review: \(action.title)") { model.prepare(action) }.disabled(!model.allowed(action))
		}

		func label(_ key: String) -> String { ProviderManagement.labels[key] ?? key }

		func priority(_ value: FilterValue, set: @escaping (FilterValue) -> Void) -> some View {
			Picker("Priority (1 is highest)", selection: Binding(get: { Int(value.string) ?? 1 }, set: { set(.integer($0)) })) {
				ForEach(1...50, id: \.self) { Text(String($0)).tag($0) }
			}
		}

		func tags(_ value: FilterValue, set: @escaping (FilterValue) -> Void) -> some View {
			let tags = model.tags
			let selected = tags.indices.filter { value.items.contains(.integer(tags[$0].id)) }
			return ProviderChoices("Tags", labels: tags.map(\.label), selected: Set(selected)) { index in
				guard tags.indices.contains(index) else { return }
				let tag = FilterValue.integer(tags[index].id)
				set(.list(value.items.contains(tag) ? value.items.filter { $0 != tag } : value.items + [tag]))
			}
		}

		@ViewBuilder var policy: some View {
			switch kind {
			case .downloadclient:
				Text("Removal asks Radarr to clear completed or failed items from the client. This can remove downloaded data.")
			case .indexer: Text("RSS checks new releases. Automatic and interactive searches are independent.")
			case .notification: Text("Only supported events are shown. Tags limit movie notifications to matching movies.")
			}
		}
	}
}
