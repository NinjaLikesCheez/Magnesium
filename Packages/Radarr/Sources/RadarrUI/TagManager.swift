import CommonUI
import RadarrAPI
import SwiftUI

struct TagManager: View {
	let session: RadarrSession
	private var model: Model { session.tagManager }
	let name: String
	@State private var draft: Draft?
	@State private var retry = UUID()

	struct Draft: Identifiable {
		let id = UUID()
		let snapshot: Snapshot
		var tagID: Int?
		var label = ""
		var rule: TagRule?

		var change: TagChange { rule.map(TagChange.rule) ?? .tag(tagID, label) }
		var removal: TagChange? {
			if let rule, rule.id > 0 { return .removeRule(rule.id) }
			return tagID.map(TagChange.removeTag)
		}
	}

	var body: some View {
		@Bindable var manager = model
		Group {
			if let draft {
				TagEditor(model: model, name: name, draft: draft) { self.draft = nil }.id(draft.id)
			} else {
				List {
					if model.busy {
						ProgressView("Loading tags")
					} else if model.stale {
						Button(model.snapshot == nil ? "Tags unavailable. Retry" : "Showing cached tags. Retry") { retry = UUID() }
					}
					if model.uncertain {
						Section {
							Text(Model.Problem.uncertain.subtitle)
							Button("Dismiss Unconfirmed Change") { model.acknowledge() }.disabled(model.stale || model.busy)
						}
					}
					if let snapshot = model.snapshot { rows(snapshot) }
				}
				.navigationTitle("Tags")
				.refreshable { await model.refresh() }
			}
		}
		.task(id: retry) { if draft == nil { await model.refresh() } }
		.radarrUpdates(session, .tags, busy: { draft != nil || model.busy }, refresh: { await model.refresh() })
		#if os(iOS)
			.panel(item: $manager.problem) { card($0) }
		#else
			.safeAreaInset(edge: .bottom) { if let problem = model.problem { card(problem) } }
		#endif
	}

	private func card(_ problem: Model.Problem) -> some View {
		ErrorPanelCard(error: problem, primaryButtonTitle: problem == .load ? "Retry" : "Done") {
			model.problem = nil
			if problem == .load { draft = nil; retry = UUID() }
		}
	}

	@ViewBuilder private func rows(_ snapshot: Snapshot) -> some View {
		Section("Tags on \(name)") {
			if snapshot.tags.isEmpty { Text("No tags").foregroundStyle(.secondary) }
			ForEach(snapshot.tags) { tag in
				Button {
					draft = Draft(snapshot: snapshot, tagID: tag.id, label: tag.label)
				} label: {
					LabeledContent(tag.label) {
						if let usage = snapshot.usage(tag.id) {
							Text("References: \(usage.reduce(0) { $0 + $1.1.count })")
						} else { Text("Usage unknown") }
					}
				}
			}
			Button("New Tag", systemImage: "plus") { draft = Draft(snapshot: snapshot) }
				.disabled(model.stale || model.busy || model.uncertain)
		}
		Section("Automatic Tagging") {
			if snapshot.rules.isEmpty { Text("No automatic rules").foregroundStyle(.secondary) }
			ForEach(snapshot.rules) { rule in
				Button(rule.name) { draft = Draft(snapshot: snapshot, rule: rule) }
			}
			if snapshot.schema.isEmpty {
				Text("No conditions available from Radarr.")
			} else if snapshot.tags.isEmpty {
				Text("Create a tag before adding a rule.")
			} else {
				Button("New Rule", systemImage: "plus") { draft = Draft(snapshot: snapshot, rule: TagRule()) }
					.disabled(model.stale || model.busy || model.uncertain)
			}
		}
	}
}

private struct TagEditor: View {
	let model: TagManager.Model
	let name: String
	@State var draft: TagManager.Draft
	let close: () -> Void
	@State private var confirming = false

	var body: some View {
		Form {
			if model.busy {
				ProgressView("Checking tags")
			} else if model.snapshot?.id != draft.snapshot.id || model.stale {
				Text("Close this editor to review current tags and references.")
			}
			if let rule = Binding($draft.rule) {
				TagRuleEditor(rule: rule, snapshot: draft.snapshot)
			} else {
				Section {
					TextField("Label", text: $draft.label)
				} footer: {
					Text("Use a unique label with letters A–Z, digits and hyphens. Radarr saves it in lowercase.")
				}
				if let id = draft.tagID { references(id) }
			}
			Section {
				Button("Save on \(name)") { submit(draft.change) }
					.disabled(!model.canSubmit(draft.change, from: draft.snapshot))
				if let removal = draft.removal {
					Button(removalTitle, role: .destructive) { confirming = true }
						.disabled(!model.canSubmit(removal, from: draft.snapshot))
						.confirmationDialog("\(removalTitle) on \(name)?", isPresented: $confirming, titleVisibility: .visible) {
							Button(removalTitle, role: .destructive) { submit(removal) }
						} message: {
							Text(draft.rule == nil ? "Removes this unused tag. No movies are deleted."
								: "Stops this rule from tagging movies. This does not run a library update.")
						}
				}
			}
		}
		.disabled(model.busy)
		.navigationTitle(draft.rule == nil ? "Tag" : "Automatic Rule")
		.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", action: close).disabled(model.busy) } }
	}

	private var removalTitle: String {
		if let id = draft.tagID, let original = draft.snapshot.tags.first(where: { $0.id == id }) {
			return "Delete Tag “\(original.label)”"
		}
		let original = draft.snapshot.rules.first { $0.id == draft.rule?.id }
		return "Delete Rule “\(original?.name ?? "")”"
	}

	private func references(_ id: Int) -> some View {
		Section("References on \(name)") {
			if let usage = draft.snapshot.usage(id) {
				if usage.isEmpty {
					Text("No references")
				} else {
					ForEach(usage, id: \.0) { group in
						DisclosureGroup("\(group.0): \(group.1.count)") {
							ForEach(group.1.sorted(), id: \.self) { reference in Text("ID \(reference)") }
						}
					}
					Text("Remove these references before deleting the tag. Renaming keeps all references.")
				}
			} else { Text("Usage unknown. Refresh before removing this tag.") }
		}
	}

	private func submit(_ change: TagChange) {
		Task { if await model.submit(change, from: draft.snapshot) { close() } }
	}
}
