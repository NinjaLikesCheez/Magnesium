import CommonUI
import RadarrAPI
import SwiftUI

struct ReleasePolicies: View {
	let session: RadarrSession
	let name: String

	var body: some View {
		Content(session: session, name: name).id(session.generation)
	}

	private struct Content: View {
		let name: String
		let session: RadarrSession
		@State private var model: Model
		@State private var review: Review?

		init(session: RadarrSession, name: String) {
			self.name = name
			self.session = session
			_model = State(initialValue: Model(session: session))
		}

		var body: some View {
			Form {
				Section {
					Text(name).font(.headline)
					Picker("Profile Type", selection: Binding(get: { model.kind }, set: { kind in
						Task { await model.load(kind) }
					})) {
						Text("Quality").tag(ReleasePolicyKind.quality)
						Text("Delay").tag(ReleasePolicyKind.delay)
						Text("Release Terms").tag(ReleasePolicyKind.terms)
					}.disabled(model.draft != nil || model.problem == .uncertain)
					if model.busy { ProgressView("Checking Radarr…") }
					if let problem = model.problem ?? (model.stale ? .changed : nil) {
						ErrorPanelCard(error: problem, primaryButtonTitle: "Check Again") {
							Task { await model.load(model.kind) }
						}
						if problem == .uncertain {
							Text("Compare the server list below before making more changes.")
							Button("Dismiss Status and Reload") { Task { await model.discard() } }
						}
					}
				}
				if let catalog = model.catalog {
					if let fields = model.fields, model.problem != .uncertain {
						editor(fields, catalog).id(fields.editID)
					} else {
						profiles(catalog).disabled(!model.editable)
					}
				}
			}
			.disabled(model.busy)
			.navigationTitle("Release Policies")
			.privacySensitive()
			.task { await model.load(model.kind) }
			.onDisappear { model.revokeReview() }
			.radarrUpdates(session, model.kind == .quality ? .formats : .tags,
				busy: { model.busy || review != nil || model.problem == .uncertain },
				refresh: { await model.load(model.kind) })
			.refreshable { await model.load(model.kind) }
			.confirmationDialog("Review changes on \(name)", isPresented: Binding(
				get: { review != nil }, set: { if !$0 { review = nil } }),
				titleVisibility: .visible, presenting: review
			) { request in
				Button(request.action, role: request.destructive ? .destructive : nil) {
					Task { await model.submit(request) }
				}
				Button("Cancel", role: .cancel) {}
			} message: { request in
				Text(request.summary(model.catalog))
			}
		}

		@ViewBuilder private func profiles(_ catalog: ReleasePolicyCatalog) -> some View {
			Section {
				Button("New Profile", systemImage: "plus") { model.draft = catalog.template }
				if catalog.rows.isEmpty { Text("No profiles yet.").foregroundStyle(.secondary) }
				if catalog.kind == .delay {
					Text("The first matching tag wins. The fallback runs last and can’t be moved or removed.")
				}
			}
			ForEach(catalog.rows) { row in
				Section {
					Button(row.title(in: catalog)) { model.draft = row }
					if catalog.kind == .quality {
						Button("Duplicate", systemImage: "plus.square.on.square") { model.draft = row.duplicate() }
					} else {
						Text(row.scope(in: catalog)).foregroundStyle(.secondary)
					}
					if let move = model.review(.raise(row.id)) {
						Button("Move Up", systemImage: "arrow.up") { review = move }
							.accessibilityLabel("Move \(row.title(in: catalog)) up")
					}
				}
			}
		}

		@ViewBuilder private func editor(_ fields: ReleasePolicyFields, _ catalog: ReleasePolicyCatalog) -> some View {
			let value = fields.draft
			Group {
				switch catalog.kind {
				case .quality: QualityPolicyEditor(fields: fields, catalog: catalog)
				case .delay: DelayPolicyEditor(fields: fields)
				case .terms: ReleaseTermsEditor(fields: fields, catalog: catalog)
				}
				if catalog.kind == .terms || (catalog.kind == .delay && value.id != 1) {
					ReleasePolicyTags(fields: fields, catalog: catalog)
				}
			}.disabled(!model.editable)
			Section {
				if let issue = catalog.issue(value) { Text(issue).foregroundStyle(.secondary) }
				Button("Review Save") { review = model.review(.save(value)) }
					.disabled(model.review(.save(value)) == nil)
				Button("Discard Draft", role: .cancel) { Task { await model.discard() } }
				if let deletion = model.review(.delete(value.id)) {
					Button("Delete Profile…", role: .destructive) { review = deletion }
				}
			}
		}
	}
}

private extension ReleasePolicy {
	func title(in catalog: ReleasePolicyCatalog) -> String {
		if catalog.kind == .delay {
			let label = id == 0 ? "New delay profile" : (id == 1 ? "Fallback" : "Delay profile \(id)")
			return "\(label) · \(self[text: "preferredProtocol"].capitalized) preferred"
		}
		if !self[text: "name"].isEmpty { return self[text: "name"] }
		return id == 0 ? "New release profile" : "Release profile \(id)"
	}

	func scope(in catalog: ReleasePolicyCatalog) -> String {
		let labels = tags.sorted().map { id in catalog.tags.first { $0.id == id }?.label ?? "Missing tag \(id)" }
		let scope = tags.isEmpty ? "All movies" : labels.joined(separator: ", ")
		if catalog.kind == .delay { return scope }
		let indexer = self[int: "indexerId"]
		let source = indexer == 0 ? "All indexers" : catalog.choices.first { $0.id == indexer }?.name ?? "Missing indexer"
		return "\(self[flag: "enabled"] ? "Enabled" : "Disabled") · \(scope) · \(source)"
	}
}

private extension ReleasePolicies.Review {
	var destructive: Bool { if case .delete = change { return true }; return false }
	var action: String {
		switch change {
		case .save: "Save Profile"
		case .delete: "Delete Profile"
		case .raise: "Move Up"
		}
	}

	func summary(_ catalog: ReleasePolicyCatalog?) -> String {
		guard let catalog else { return "" }
		let target: ReleasePolicy?
		switch change {
		case .save(let value): target = value
		case .delete(let id), .raise(let id): target = catalog.rows.first { $0.id == id }
		}
		guard let target else { return "" }
		let title = target.title(in: catalog)
		if catalog.kind == .quality {
			return destructive ? "Delete \(title)? Reassign movies, collections and import lists first."
				: "Save \(title)? These settings affect future grabs and upgrades for movies using this profile."
		}
		let effect = catalog.kind == .delay ? "which delays apply" : "which releases are accepted"
		return "\(title) · \(target.scope(in: catalog)). This changes \(effect) for matching movies."
	}
}
