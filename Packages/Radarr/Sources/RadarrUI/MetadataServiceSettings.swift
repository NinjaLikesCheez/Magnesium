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
	@State private var syncReview: UUID?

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
			if kind == .importlist, model.current {
				AdministrationSyncStatus(session: model.session, track: model.listSync, title: "List Sync")
			}
			if !original.isEmpty {
				Section {
					Picker(kind == .metadata ? "Certification country" : "Clean library", selection: $selection) {
						ForEach(kind.options, id: \.self) { Text(label($0)).tag($0) }
					}
					Button("Review Change") { review.stage(selection, revision: model.listSync.revision) }
						.disabled(original[kind.setting] == .text(selection))
				} footer: {
					if kind == .metadata {
						Text("Use this country for future TMDB certifications. Saving does not request a library refresh.")
					} else {
						Text("On future full syncs, cleaning affects every library movie absent from all lists, even manual additions.")
					}
				}.disabled(!model.canChange(kind) || syncReview != nil || review.value != nil)
				if let value = review.value {
					Section("Confirm Global Setting") {
						Text(label(value))
						if review.destructive {
							Label("Every movie outside your lists is at risk.", systemImage: "exclamationmark.triangle")
							if value == "removeAndDelete" { Text("Radarr can permanently delete movie files.") }
						}
						Button("Save Setting", role: review.destructive ? .destructive : nil) {
							let revision = review.revision
							guard let value = review.take() else { return }
							Task { await save(value, revision: revision) }
						}.disabled(selection != value)
						Button("Cancel", role: .cancel) { review.cancel() }
					}.disabled(!model.canChange(kind))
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
			if let reviewed = syncReview {
				ForEach(lists.filter { $0["enabled"] == .flag(true) }, id: \.id) { row in
					Text(verbatim: row.name).privacySensitive()
				}
				Text("Sync can add movies, monitor collections and launch searches. Cleaning: \(label(selection)).")
				if selection == "removeAndDelete" {
					Text("This sync can permanently delete files for every movie outside your lists.")
				}
				Button("Sync Now", role: .destructive) {
					guard syncReview == reviewed, original[kind.setting] == .text(selection), review.value == nil else { return }
					syncReview = nil
					Task { [original, lists] in
						await model.syncLists(original: original, lists: lists, reviewed: reviewed)
					}
				}
				.disabled(!model.canChange(kind) || model.listSync.revision != reviewed
					|| !lists.contains { $0["enabled"] == .flag(true) })
				Button("Cancel", role: .cancel) { syncReview = nil }
			} else if model.listSync.available {
				Button("Review List Sync") {
					let revision = model.listSync.revision
					Task {
						if let rows = await model.run({ try await $0.services(.importlist) }),
							model.listSync.revision == revision, model.canChange(kind) {
							lists = rows
							syncReview = revision
						}
					}
				}.disabled(!model.canChange(kind))
			}
		}.disabled(model.busy || original[kind.setting] != .text(selection) || review.value != nil)
	}

	private func load() async {
		review.cancel()
		syncReview = nil
		guard let settings = await model.run({ [kind] in try await $0.serviceSettings(kind) }) else { return }
		original = settings
		selection = settings[kind.setting]?.string ?? ""
	}

	private func save(_ value: String, revision: UUID?) async {
		guard model.canChange(kind), await model.run(writing: true, authorize: { [model, kind] in
			kind != .importlist || (model.listSync.available && revision == model.listSync.revision)
		}, { [kind, original] client in
			try await client.saveServiceSettings(kind, original: original, setting: value)
		}) != nil else { return }
		original[kind.setting] = .text(value)
		model.message = "Setting saved. No sync or refresh requested."
	}
}
