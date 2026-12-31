import CommonUI
import RadarrAPI
import SwiftUI

struct CustomFormats: View {
	let session: RadarrSession
	let name: String
	private var model: Model { session.customFormats }
	@State private var selected: Set<Int> = []
	@State private var editingToken: UUID?
	private var expired: Bool { editingToken != nil && editingToken != model.token }
	@State private var confirmation: Review?
	@State private var draft: CustomFormat?
	@State private var source = ""
	@State private var invalid = false
	@State private var importing = false
	@State private var preview: String?

	var body: some View {
		Form {
			Section {
				Text(name).font(.headline)
				if model.busy { ProgressView("Checking Radarr…") }
				if let problem = model.problem ?? (model.stale || expired ? .changed : nil) {
					ErrorPanelCard(error: problem, primaryButtonTitle: draft == nil ? "Reload" : "Discard Edits and Reload") {
						clear()
						Task { await model.refresh() }
					}
					if problem == .uncertain {
						ForEach(model.pendingRows) { row in
							LabeledContent(row.name, value: model.unconfirmed.contains(row.id) ? "Not confirmed" : "Verified")
						}
						Button("Dismiss Status") { model.dismissStatus() }
					}
				}
			}.disabled(model.busy)
			if let catalog = model.snapshot {
				Group {
					if let draft {
						editor(draft, catalog)
					} else if importing {
						importSection
					} else {
						list(catalog)
					}
				}.disabled(!model.editable || expired)
			}
		}
		.privacySensitive()
		.navigationTitle("Custom Formats")
		.task { await model.refresh(preservingDraft: editingToken != nil) }
		.radarrUpdates(session, .formats, busy: {
			model.busy || confirmation != nil
		}, refresh: { await model.refresh(preservingDraft: editingToken != nil) })
		.confirmationDialog("Review changes on \(name)", isPresented: Binding(
			get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
			titleVisibility: .visible, presenting: confirmation
		) { request in
			Button(request.action, role: request.destructive ? .destructive : nil) {
				clear()
				Task { await model.submit(request) }
			}
			Button("Cancel", role: .cancel) {}
		} message: { request in
			Text(request.summary(model.snapshot))
		}
	}

	private func clear() {
		editingToken = nil
		draft = nil
		selected = []
		importing = false
		source = ""
		invalid = false
		preview = nil
	}

	private var importSection: some View {
		Section("Import as a New Format") {
			TextField("Paste format JSON", text: $source, axis: .vertical).autocorrectionDisabled()
			if invalid { Text("Enter one valid Radarr format with conditions, up to 1 MB.") }
			Button("Preview Import") {
				draft = try? CustomFormat.importing(source)
				invalid = draft == nil
			}
			Button("Cancel", role: .cancel) { clear() }
		}
	}

	@ViewBuilder private func list(_ catalog: FormatCatalog) -> some View {
		Section {
			if selected.isEmpty {
				Button("New Format", systemImage: "plus") { editingToken = model.token; draft = CustomFormat() }
				Button("Import JSON", systemImage: "square.and.arrow.down") { editingToken = model.token; importing = true }
			} else {
				reviewButton("Include When Renaming", .rename(selected, true))
				reviewButton("Exclude When Renaming", .rename(selected, false))
				reviewButton("Delete Selected", .delete(selected), role: .destructive)
				if !catalog.allows(.delete(selected)) { Text("Clear nonzero profile scores in Radarr before deleting.") }
				Button("Clear Selection") { clear() }
			}
		}
		Section("Formats") {
			if catalog.rows.isEmpty { Text("No custom formats") }
			ForEach(catalog.rows) { row in
				VStack(alignment: .leading) {
					Toggle(row.name, isOn: Binding(get: { selected.contains(row.id) }, set: { value in
						if value { selected.insert(row.id) } else { selected.remove(row.id) }
						editingToken = selected.isEmpty ? nil : model.token
					})).accessibilityLabel("Select \(row.name)")
					Text(row.includeWhenRenaming ? "Included when renaming" : "Excluded when renaming")
						.font(.subheadline).foregroundStyle(.secondary)
					Text(catalog.impact(row.id)).font(.footnote)
					if selected.isEmpty {
						Button("Edit or Share") { editingToken = model.token; draft = row }
							.buttonStyle(.plain).foregroundStyle(.tint)
					}
				}
			}
		}
	}

	@ViewBuilder private func editor(_ row: CustomFormat, _ catalog: FormatCatalog) -> some View {
		let binding = Binding(get: { draft ?? row }, set: { draft = $0; preview = nil })
		Section(importing ? "Import Preview" : "Format") {
			TextField("Format name", text: binding.name)
			if catalog.collision(row) { Text("That name is already in use. Choose another name.") }
			Toggle("Include When Renaming", isOn: binding.includeWhenRenaming)
			Text(catalog.impact(row.id)).font(.footnote)
		}
		FormatConditions(draft: binding, catalog: catalog)
		Section {
			reviewButton("Review Save", .save(row))
			Button("Cancel", role: .cancel) { clear() }
			Button("Preview Export") { preview = try? row.exported() }
		}
		if let preview {
			Section("Export Without Server ID") {
				Text("Check for private names, expressions and extra fields before sharing.")
				Text(verbatim: preview).font(.caption.monospaced())
				#if os(iOS) || os(macOS) || os(visionOS)
					ShareLink(item: preview)
				#endif
			}
		}
	}

	private func reviewButton(_ title: String, _ change: FormatChange, role: ButtonRole? = nil) -> some View {
		Button(title, role: role) { confirmation = model.review(change) }.disabled(model.review(change) == nil)
	}
}

private extension FormatCatalog {
	func impact(_ id: Int) -> String {
		if id == 0 { return "Radarr adds this format to all quality profiles." }
		let scores = profiles.compactMap { profile -> String? in
			guard let item = profile.formatItems.first(where: { $0.format == id }) else { return nil }
			return "\(profile.name): \(item.score)"
		}
		return scores.isEmpty ? "No profile scores" : scores.joined(separator: ", ")
	}
}

private extension CustomFormats.Review {
	var destructive: Bool { if case .delete = change { return true }; return false }
	var action: String {
		switch change {
		case .delete: "Delete Formats"
		case .save: "Save Format"
		case .rename(_, let include): include ? "Include When Renaming" : "Exclude When Renaming"
		}
	}

	func summary(_ catalog: FormatCatalog?) -> String {
		guard let catalog else { return "" }
		if case .save(let row) = change { return "\(row.name) changes release matching. \(catalog.impact(row.id))" }
		let rows = catalog.rows.filter { change.ids.contains($0.id) }
		let effect = destructive ? "Removes formats from all quality profiles." : "Changes future file naming only."
		return ([effect] + rows.map { "\($0.name) — \(catalog.impact($0.id))" }).joined(separator: "\n")
	}
}
