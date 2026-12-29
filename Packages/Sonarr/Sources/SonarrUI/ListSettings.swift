import SonarrAPI
import SwiftUI

struct ListTargets: View {
	let client: Client
	@Binding var values: [String: Wire]
	let bulk: Bool
	@State private var profiles: [Named] = []
	@State private var folders: [RootFolder] = []
	var body: some View {
		Picker(
			"Root folder",
			selection: Binding(
				get: { values["rootFolderPath"]?.string ?? "" },
				set: { path in
					values["rootFolderPath"] = path.isEmpty ? nil : .text(path)
				})
		) {
			Text(bulk ? "Unchanged" : "Choose").tag("")
			ForEach(folders) { Text($0.path).tag($0.path) }
		}
		Picker(
			"Quality profile",
			selection: Binding(
				get: { values["qualityProfileId"]?.integer ?? 0 },
				set: { id in
					values["qualityProfileId"] = id == 0 ? nil : .int(id)
				})
		) {
			Text(bulk ? "Unchanged" : "Choose").tag(0)
			ForEach(profiles.compactMap(\.id), id: \.self) { id in
				Text(profiles.first { $0.id == id }?.name ?? "#\(id)").tag(id)
			}
		}.task {
			profiles = (try? await client.profiles()) ?? []
			folders = (try? await client.roots()) ?? []
		}
	}
}

extension ProviderEditor {
	var listOptions: some View {
		Section("List imports") {
			flag("enableAutomaticAdd", "Add series automatically")
			flag("searchForMissingEpisodes", "Search when added")
			flag("seasonFolder", "Season folders")
			Picker("Monitoring", selection: string("shouldMonitor")) {
				ForEach(MonitorPreset.regular, id: \.self) { Text($0.label).tag($0.rawValue) }
			}
			Picker("New seasons", selection: string("monitorNewItems")) {
				Text("Monitor").tag("all")
				Text("Ignore").tag("none")
			}
			Picker("Series type", selection: string("seriesType")) {
				ForEach(["standard", "anime", "daily"], id: \.self) { Text($0.capitalized).tag($0) }
			}
			ListTargets(
				client: client,
				values: Binding(
					get: {
						if case .map(let fields) = draft.resource { return fields }
						return [:]
					}, set: { draft.resource = .map($0) }), bulk: false)
			LabeledContent("Minimum refresh interval", value: draft.resource["minRefreshInterval"].string)
			Text("Automatic additions can start downloads. Saving does not run a manual sync.")
		}
	}
}

struct ListSync: View {
	let client: Client
	let server: String
	let jobs: Jobs
	@State private var confirm = false
	var body: some View {
		NavigationLink("Exclusions") { ExclusionList(client: client, server: server) }
		NavigationLink("Sync Policy") { ServerPreferences(client: client, server: server, section: .importlist) }
		Button("Sync Lists Now") { confirm = true }.disabled(jobs.busy(.maintenance(.lists)))
			.actionProgress(jobs.busy(.maintenance(.lists)), "Syncing lists")
			.confirmationDialog("Sync lists on \(server)?", isPresented: $confirm, titleVisibility: .visible) {
				Button("Sync Lists", role: .destructive) { Task { await jobs.submit(.maintenance(.lists)) } }
			} message: {
				Text("This may add shows, start downloads or unmonitor shows missing from the lists.")
			}
	}
}
