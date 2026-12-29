import SonarrAPI
import SwiftUI

struct ExclusionList: View {
	let client: Client
	let server: String
	@State private var rows: [Exclusion] = []
	@State private var page = 1
	@State private var more = true
	@State private var busy = false
	@State private var selected = Set<Int>()
	@State private var editing: Exclusion?
	@State private var reviewing = false
	@State private var message: String?
	var body: some View {
		List {
			if let message { Text(message) }
			Button("Add Exclusion") { editing = Exclusion(tvdbId: 0, title: "") }
			ForEach(rows) { item in
				if let id = item.id {
					HStack {
						Toggle(
							"",
							isOn: Binding(
								get: { selected.contains(id) },
								set: { active in
									if active { selected.insert(id) } else { selected.remove(id) }
								})
						).labelsHidden().accessibilityLabel("Select TVDB \(item.tvdbId)")
						Button {
							editing = item
						} label: {
							VStack(alignment: .leading) {
								Text(item.title); Text("TVDB \(item.tvdbId)").font(.caption)
							}
						}.buttonStyle(.plain)
					}
				}
			}
			if busy {
				ProgressView()
			} else if more {
				Button("Load More") { Task { await load(false) } }
			} else if rows.isEmpty {
				Text("No exclusions")
			}
			if !selected.isEmpty {
				Button("Remove Selected (\(selected.count))", role: .destructive) { reviewing = true }
			}
		}
		.navigationTitle("List Exclusions")
		.disabled(busy)
		.task { await load(true) }
		.refreshable { await load(true) }
		.sheet(
			item: $editing, onDismiss: { Task { await load(true) } },
			content: { item in
				ExclusionEditor(client: client, server: server, draft: item)
			}
		)
		.confirmationDialog("Remove exclusions on \(server)?", isPresented: $reviewing, titleVisibility: .visible) {
			Button("Remove Exclusions", role: .destructive) { Task { await remove() } }
		} message: {
			let names = rows.filter { selected.contains($0.id ?? 0) }.map { "\($0.title) (TVDB \($0.tvdbId))" }
			Text(names.joined(separator: ", ") + "\nThese shows could be added again during the next list sync.")
		}
	}
	private func load(_ reset: Bool) async {
		guard !busy else { return }
		busy = true
		defer { busy = false }
		if reset { rows = []; page = 1; selected = []; more = true }
		do {
			let result = try await client.exclusions(page)
			var seen = Set(rows.compactMap(\.id))
			rows += result.records.filter { seen.insert($0.id ?? 0).inserted }
			more = !result.records.isEmpty && result.page * result.pageSize < result.totalRecords
			page += 1
			message = nil
		} catch { message = "Could not load exclusions. Pull to retry." }
	}
	private func remove() async {
		guard !busy, !selected.isEmpty else { return }
		busy = true
		var verified = true
		do { try await client.deleteExclusions(selected) } catch { verified = false }
		busy = false
		await load(true)
		if !verified { message = "Removal not verified. Review the refreshed exclusions." }
	}
}

private struct ExclusionEditor: View {
	let client: Client
	let server: String
	@State var draft: Exclusion
	@State private var term = ""
	@State private var results: [LookupHit] = []
	@State private var message: String?
	@State private var busy = false
	@State private var uncertain = false
	@State private var review = false
	@Environment(\.dismiss) private var dismiss
	var body: some View {
		NavigationStack {
			Form {
				if let message { Text(message) }
				TextField("Series or TVDB identifier", text: $term)
				Button("Find Series") { Task { await lookup() } }.disabled(term.isEmpty)
				ForEach(results) { hit in
					Button("\(hit.record.title) · TVDB \(hit.id)") {
						draft.tvdbId = hit.id; draft.title = hit.record.title
					}
				}
				Section("Exclusion") {
					TextField("Title", text: $draft.title)
					Text("TVDB \(draft.tvdbId)")
					Button("Save Exclusion") { review = true }.disabled(uncertain || draft.tvdbId <= 0 || draft.title.isEmpty)
				}
			}
			.navigationTitle("Exclude Series")
			.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
			.disabled(busy).interactiveDismissDisabled(busy)
			.confirmationDialog("Exclude on \(server)?", isPresented: $review, titleVisibility: .visible) {
				Button("Save") { Task { await save() } }
			} message: {
				Text("Prevent lists from adding \(draft.title) (TVDB \(draft.tvdbId)).")
			}
		}
	}
	private func lookup() async {
		guard !busy else { return }
		busy = true
		results = []
		defer { busy = false }
		do { results = try await client.lookup(term); message = results.isEmpty ? "No matches" : nil } catch {
			message = "Lookup failed."
		}
	}
	private func save() async {
		guard !busy, !uncertain else { return }
		busy = true
		defer { busy = false }
		do { try await client.saveExclusion(draft); dismiss() } catch Failure.validation {
			message = "Check the title and TVDB ID. This series may already be excluded."
		} catch { uncertain = true; message = "Change not verified. Close to reload exclusions." }
	}
}
