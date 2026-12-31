import CommonUI
import RadarrAPI
import SwiftUI

struct MetadataServiceSettings: View {
	@State private var model: ListAndMetadata.Model
	let kind: ListService
	@State private var original: [String: FilterValue] = [:]
	@State private var selection = ""
	@State private var review = ListAndMetadata.PolicyReview()
	@State private var lists: [ProviderResource] = []
	@State private var syncing = false
	@State private var job: ListServiceSync?

	init(session: RadarrSession, kind: ListService) {
		_model = State(initialValue: ListAndMetadata.Model(session: session))
		self.kind = kind
	}

	private func label(_ value: String) -> String {
		switch value {
		case "disabled": "Disabled"
		case "logOnly": "Log only"
		case "keepAndUnmonitor": "Keep movies and stop monitoring"
		case "removeAndKeep": "Remove movies but keep files"
		case "removeAndDelete": "Remove movies and delete files"
		default: Locale.current.localizedString(forRegionCode: value.uppercased()) ?? value.uppercased()
		}
	}

	var body: some View {
		Form {
			ListServiceStatus(model: model, refresh: load)
			if !original.isEmpty {
				Section {
					Picker(kind == .metadata ? "Certification country" : "Clean library", selection: $selection) {
						ForEach(kind.options, id: \.self) { Text(label($0)).tag($0) }
					}
					Button("Review Change") { review.stage(selection) }
						.disabled(original[kind.setting] == .text(selection))
				} footer: {
					if kind == .metadata {
						Text("Use this country for future TMDB certifications. Saving does not request a library refresh.")
					} else {
						Text("On future full syncs, cleaning affects every library movie absent from all lists, even manual additions.")
					}
				}.disabled(!model.ready || job?.active == true || syncing || review.value != nil)
				if let value = review.value {
					Section("Confirm Global Setting") {
						Text(label(value))
						if review.destructive {
							Label("Every movie outside your lists is at risk.", systemImage: "exclamationmark.triangle")
							if value == "removeAndDelete" { Text("Radarr can permanently delete movie files.") }
						}
						Button("Save Setting", role: review.destructive ? .destructive : nil) {
							guard let value = review.take() else { return }
							Task { await save(value) }
						}.disabled(selection != value)
						Button("Cancel", role: .cancel) { review.cancel() }
					}.disabled(!model.ready)
				}
				if kind == .importlist { syncSection }
			}
		}
		.navigationTitle(kind == .metadata ? "Metadata Source" : "Sync and Cleaning")
		.task { model.appear(); await load() }
		.onDisappear { model.leave() }
	}

	private var syncSection: some View {
		Section("Full List Sync") {
			if let job {
				Text("Command \(job.id): \(job.state.rawValue)")
				if job.active { Button("Check Status") { Task { await check(job.id) } }.disabled(model.busy) }
			}
			if syncing {
				ForEach(lists.filter { $0["enabled"] == .flag(true) }, id: \.id) { row in
					Text(verbatim: row.name).privacySensitive()
				}
				Text("Sync can add movies, monitor collections and launch searches. Cleaning: \(label(selection)).")
				if selection == "removeAndDelete" {
					Text("This sync can permanently delete files for every movie outside your lists.")
				}
				Button("Sync Now", role: .destructive) { Task { await sync() } }
					.disabled(!model.ready || !lists.contains { $0["enabled"] == .flag(true) })
				Button("Cancel", role: .cancel) { syncing = false }
			} else if job?.active != true {
				Button("Review List Sync") {
					Task {
						if let rows = await model.run({ try await $0.services(.importlist) }) {
							lists = rows
							syncing = true
						}
					}
				}
			}
		}.disabled(model.busy || original[kind.setting] != .text(selection) || review.value != nil)
	}

	private func load() async {
		review.cancel()
		syncing = false
		guard let settings = await model.run({ [kind] in try await $0.serviceSettings(kind) }) else { return }
		original = settings
		selection = settings[kind.setting]?.string ?? ""
	}

	private func save(_ value: String) async {
		guard await model.run(writing: true, { [kind, original] client in
			try await client.saveServiceSettings(kind, original: original, setting: value)
		}) != nil else { return }
		original[kind.setting] = .text(value)
		model.message = "Setting saved. No sync or refresh requested."
	}

	private func sync() async {
		guard syncing, job?.active != true else { return }
		syncing = false
		guard let result = await model.run(writing: true, { [original, lists] in
			try await $0.syncLists(original: original, lists: lists)
		}) else { return }
		update(result)
	}

	private func check(_ id: Int) async {
		if let result = await model.run({ try await $0.listSyncStatus(id) }) { update(result) }
	}

	private func update(_ result: ListServiceSync) {
		job = result
		if !result.active && result.state != .completed { model.problem = .failed }
	}
}
