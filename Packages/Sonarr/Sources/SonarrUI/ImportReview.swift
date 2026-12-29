import SonarrAPI
import SwiftUI

extension Discovery {
	func recheck(_ files: [ImportRow], edits: ImportEdits, client: Client) async -> Bool {
		let token = UUID()
		revision = token
		do {
			let updated = try await client.recheck(files, edits: edits)
			guard token == revision, !Task.isCancelled else { return false }
			let changes = Dictionary(uniqueKeysWithValues: updated.map { ($0.path, $0) })
			rows = rows.map { changes[$0.path] ?? $0 }
			edited = true
			return true
		} catch { return false }
	}
	func reconcile(_ files: [ImportRow], events: [HistoryEvent]) {
		let confirmed = Set(files.filter { $0.confirmed(by: events) }.map(\.id))
		let unresolved = Set(files.map(\.id)).subtracting(confirmed)
		rows.removeAll { confirmed.contains($0.id) }
		selection.subtract(files.map(\.id))
		uncertain.formUnion(unresolved)
		edited = true
		problem =
			unresolved.isEmpty
			? "Imported \(confirmed.count) files."
			: "Confirmed \(confirmed.count) of \(files.count). Check History for the remaining files before retrying."
	}
}

struct ImportActions: View {
	let library: Library
	let model: Discovery
	@State private var editor: FileGroup?
	@State private var review: FileGroup?
	private var selected: [ImportRow] { model.rows.filter { model.selection.contains($0.id) } }
	var body: some View {
		Section {
			ForEach(model.rows) { row in
				VStack(alignment: .leading, spacing: 10) {
					Button {
						if !model.selection.insert(row.id).inserted { model.selection.remove(row.id) }
					} label: {
						HStack(alignment: .top) {
							Image(systemName: model.selection.contains(row.id) ? "checkmark.circle.fill" : "circle").font(.title2)
								.foregroundStyle(.tint)
							ImportLabel(row: row).frame(maxWidth: .infinity, alignment: .leading)
						}.contentShape(Rectangle())
					}.buttonStyle(.plain)
					if model.uncertain.contains(row.id) {
						Text("Previous import unconfirmed. Verify in History before starting a new preview.").font(.caption)
					}
					Button("Correct Match", systemImage: "pencil") { editor = FileGroup(rows: [row]) }.buttonStyle(.bordered)
				}
			}
		} header: {
			HStack {
				Text("\(model.selection.count) of \(model.rows.count) selected")
				Spacer()
				Button(model.selection.count == model.rows.count ? "Clear" : "Select All") {
					model.selection = model.selection.count == model.rows.count ? [] : Set(model.rows.map(\.id))
				}.frame(minHeight: 44)
			}.textCase(nil)
		}
		.sheet(item: $editor) { files in ImportEditor(library: library, model: model, files: files) }
		.sheet(item: $review) { files in ManualReview(library: library, model: model, files: files) }
		if !selected.isEmpty {
			Section {
				Button("Edit Selected") { editor = FileGroup(rows: selected) }
				Button("Review Import") { review = FileGroup(rows: selected) }.buttonStyle(.borderedProminent).controlSize(
					.large
				)
				.disabled(selected.contains { !$0.readyToImport || model.uncertain.contains($0.id) })
				if selected.contains(where: { !$0.readyToImport }) {
					Text("Resolve incomplete or rejected matches before importing.")
				}
			}
		}
	}
}

struct ManualReview: View {
	let library: Library
	let model: Discovery
	let files: FileGroup
	@State private var mode = ImportMode.auto
	@State private var confirm = false
	@State private var busy = false
	@State private var command: Int?
	@State private var since = Date().ISO8601Format()
	@State private var message: String?
	@Environment(\.dismiss) private var dismiss
	private var conflict: Bool {
		let ids = files.rows.flatMap { $0.episodes?.map(\.id) ?? [] }
		return Set(ids).count != ids.count
	}
	var body: some View {
		NavigationStack {
			List {
				if let message { Text(message) }
				if let command, let job = library.jobs.jobs[command] {
					HStack {
						ProgressView(); Text(job.message ?? job.status.capitalized)
					}
				}
				Section {
					Picker("Mode", selection: $mode) {
						ForEach(ImportMode.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
					}.pickerStyle(.segmented)
				} footer: {
					Text(
						mode == .auto
							? "Sonarr decides whether to move or copy."
							: mode == .move ? "Move removes the source after import." : "Copy leaves the source in place.")
				}
				if conflict {
					Label(
						"Multiple files target the same episode. Select one file per episode.",
						systemImage: "exclamationmark.triangle")
				}
				ForEach(files.rows) { row in
					Section {
						ImportLabel(row: row)
						LabeledContent("Source", value: row.path)
						LabeledContent("Destination", value: row.series?.path ?? "Unknown")
						if let group = row.releaseGroup { LabeledContent("Group", value: group) }
						LabeledContent("Release", value: row.releaseType ?? "Unknown")
						LabeledContent("Indexer flags", value: String(row.indexerFlags ?? 0))
					}
				}
			}.disabled(busy)
				.navigationTitle("Review Import")
				.toolbar {
					ToolbarItem(placement: .cancellationAction) {
						if command != nil {
							Button("Close") {
								model.reconcile(files.rows, events: [])
								model.problem = "Import still running. Check History before starting another preview."
								dismiss()
							}
						} else {
							Button("Cancel") { dismiss() }.disabled(busy)
						}
					}
				}
				.safeAreaInset(edge: .bottom) {
					Button {
						confirm = true
					} label: {
						Text(busy ? "Importing…" : "Import Selected (\(files.rows.count))").frame(maxWidth: .infinity)
					}
					.buttonStyle(.borderedProminent).controlSize(.large).padding().background(.bar).disabled(busy || conflict)
				}
				.confirmationDialog("Import on \(library.serverName)?", isPresented: $confirm, titleVisibility: .visible) {
					Button("Import Selected", role: .destructive) { submit() }
					Button("Cancel", role: .cancel) {}
				} message: {
					Text("\(mode.rawValue.capitalized) mode · \(files.rows.count) files. Existing files may be replaced.")
				}
				.onChange(of: library.jobs.revision) { finish() }
		}
		.interactiveDismissDisabled(busy)
	}
	private func submit() {
		guard !busy, !conflict else { return }
		busy = true
		since = Date().ISO8601Format()
		Task {
			do {
				let job = try await library.client.manualImport(files.rows, mode: mode)
				since = job.queued ?? since
				command = job.id
				library.jobs.trackImport(job)
				message = "Sonarr is processing the selected files."
				finish()
			} catch {
				await reconcile()
			}
		}
	}
	private func finish() {
		guard let id = command, !library.jobs.tracking(id) else { return }
		command = nil
		Task { await reconcile() }
	}
	private func reconcile() async {
		let events = try? await library.client.historySince(since)
		model.reconcile(files.rows, events: events ?? [])
		library.activityRevision = UUID()
		await library.refresh()
		busy = false
		dismiss()
	}
}
