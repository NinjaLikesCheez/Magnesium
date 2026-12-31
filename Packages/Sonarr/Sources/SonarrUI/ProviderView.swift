import SonarrAPI
import SwiftUI

struct ProviderSettings: View {
	let client: Client
	let server: String
	let jobs: Jobs
	var body: some View {
		List {
			ForEach(ProviderType.allCases, id: \.rawValue) { kind in
				NavigationLink(kind.title) { ProviderList(client: client, server: server, type: kind, jobs: jobs) }
			}
		}.navigationTitle("Providers")
	}
}

struct ProviderList: View {
	let client: Client
	let server: String
	let type: ProviderType
	let jobs: Jobs
	@State private var sync = false
	@State private var providers = ServerSnapshot<[Provider]>()
	@State private var templates = ServerSnapshot<[Provider]>()
	@State private var draft: Provider?
	@State private var testing = false
	@State private var confirming = false
	@State private var results: [ProviderTest]?
	@State private var message: String?
	var body: some View {
		List {
			if let message { Text(message) }
			if type == .metadata {
				Section("Metadata source") {
					Text("TheTVDB provides series and episode information. The source is read only in Sonarr v4.")
					if let url = URL(string: "https://www.thetvdb.com/subscribe") {
						Link("About TheTVDB subscriptions", destination: url)
					}
					Text("Enabled consumers can create or replace metadata and artwork in library folders.")
				}
			}
			if type == .importlist { ListSync(client: client, server: server, jobs: jobs) }
			if type == .downloadclient {
				NavigationLink("Download Handling") {
					ServerPreferences(client: client, server: server, section: .downloadclient)
				}
			}
			if type == .indexer {
				NavigationLink("Indexer Options") { ServerPreferences(client: client, server: server, section: .indexer) }
				Button("Sync RSS Now") { sync = true }.disabled(jobs.busy(.maintenance(.feeds)))
					.actionProgress(jobs.busy(.maintenance(.feeds)), "Syncing RSS")
			}
			if !type.switches.isEmpty, let items = providers.value, !items.isEmpty {
				NavigationLink("Bulk Edit") { ProviderBulkView(client: client, server: server, type: type, items: items) }
			}
			ServerSection(title: server, snapshot: providers, refresh: refresh) { items in
				if items.isEmpty { Text("No providers configured") }
				ForEach(items) { item in
					HStack {
						Button {
							draft = item
						} label: {
							VStack(alignment: .leading) {
								Text(item.title).font(.headline)
								if type == .downloadclient { ClientSummary(item: item) }
								if type == .indexer {
									Text(item.resource["protocol"].string.capitalized + " · Priority " + item.resource["priority"].string)
								}
								if type == .metadata { Text(item.resource["enable"].enabled ? "Enabled" : "Disabled") }
								if type == .notification { Text("Active events: " + String(ConnectEvent.active(item.resource).count)) }
								Text(item.resource["implementationName"].string).foregroundStyle(.secondary)
								if let results {
									if let test = results.first(where: { $0.id == item.serverID }) {
										Text(test.passed ? "Test passed" : "Test failed. Check this provider.")
									} else {
										Text("Not tested")
									}
								}
							}
						}.buttonStyle(.plain)
						Spacer()
						Button("Duplicate", systemImage: "plus.square.on.square") { draft = item.duplicate }.labelStyle(.iconOnly)
							.buttonStyle(.plain)
					}
				}
			}
			Button("Test All Enabled Providers") { confirming = true }
			ServerSection(title: "Add Provider", snapshot: templates, refresh: readTemplates) { items in
				ForEach(items) { item in Button(item.title) { draft = item } }
			}
		}
		.navigationTitle(type.title)
		.safeAreaInset(edge: .bottom) { JobBanner(jobs: jobs) }
		.task { await jobs.watch() }
		.confirmationDialog("Sync RSS on \(server)?", isPresented: $sync, titleVisibility: .visible) {
			Button("Sync RSS") { Task { await jobs.submit(.maintenance(.feeds)) } }
		} message: {
			Text(Maintenance.feeds.impact)
		}
		.disabled(testing)
		.task {
			await refresh(); await readTemplates()
		}
		.refreshable {
			await refresh(); await readTemplates()
		}
		.confirmationDialog("Test all on \(server)?", isPresented: $confirming, titleVisibility: .visible) {
			Button("Test All") { Task { await testAll() } }
		} message: {
			Text("Tests may contact external services or send notifications. They do not save changes.")
		}
		.sheet(
			item: $draft, onDismiss: { Task { await refresh() } },
			content: { item in
				ProviderEditor(client: client, server: server, type: type, draft: item)
			})
	}
	private func refresh() async {
		results = nil
		await providers.refresh { try await client.providers(type) }
	}
	private func readTemplates() async { await templates.refresh { try await client.providers(type, templates: true) } }
	func testAll() async {
		guard !testing else { return }
		testing = true
		results = nil
		message = nil
		defer { testing = false }
		do { results = try await client.testProviders(type) } catch { message = "Could not verify test results." }
	}
}

struct ProviderEditor: View {
	let client: Client
	let server: String
	let type: ProviderType
	@State var draft: Provider
	@Environment(\.dismiss) private var dismiss
	@State private var operation: Client.ProviderOperation?
	@State private var busy = false
	@State private var uncertain = false
	@State private var message: String?
	@State private var tags: [Named] = []
	var body: some View {
		NavigationStack {
			Form {
				if let message { Text(message) }
				Section(draft.resource["implementationName"].string) {
					TextField("Name", text: string("name"))
					if draft.resource["enable"] != .null { flag("enable", "Enabled") }
					TagPicker(
						tags: tags,
						selection: Binding(
							get: { Set(draft.resource["tags"].items.compactMap(\.integer)) },
							set: {
								draft.resource["tags"] = .list($0.sorted().map(Wire.int))
							}), source: client)
					if !draft.resource["message"]["message"].string.isEmpty {
						Text(HistoryEvent.safe(draft.resource["message"]["message"].string))
					}
				}
				if type == .notification { triggers }
				if type == .importlist { listOptions }
				if type == .indexer { indexerOptions }
				if type == .downloadclient {
					Section("Download handling") {
						Text(draft.resource["protocol"].string.capitalized)
						numeric("priority", "Priority", 1...50)
						forClient("removeCompletedDownloads")
						forClient("removeFailedDownloads")
						Text("These options affect downloads in the external client, not just Sonarr’s queue.")
					}
				}
				if type == .metadata {
					Text("When enabled, Sonarr may write metadata and artwork beside existing media on " + server + ".")
				}
				ProviderFields(client: client, type: type, draft: $draft)
				Section {
					if draft.changedHeaderDestination {
						Text("Restore the original destination or remove the saved headers in Sonarr and reload.")
					}
					Button("Test Provider") { operation = .test }.disabled(draft.changedHeaderDestination)
					Button("Save Provider") { operation = .save }
						.disabled(uncertain || draft.changedHeaderDestination || draft.resource["name"].string.isEmpty)
					if draft.serverID != nil {
						Button("Delete Provider", role: .destructive) { operation = .delete }.disabled(uncertain)
					}
				}
				if busy { ProgressView() }
			}
			.navigationTitle(draft.title)
			.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
			.disabled(busy).interactiveDismissDisabled(busy)
			.task { tags = (try? await client.tags()) ?? [] }
			.onChange(of: draft.resource) { if !uncertain { message = nil } }
			.confirmationDialog(
				"Confirm on \(server)", isPresented: Binding(get: { operation != nil }, set: { if !$0 { operation = nil } }),
				titleVisibility: .visible, presenting: operation
			) { action in
				switch action {
				case .test: Button("Test Only") { Task { await submit(action) } }
				case .delete: Button("Delete", role: .destructive) { Task { await submit(action) } }
				case .save: Button("Save") { Task { await submit(action) } }
				}
			} message: { action in
				Text(
					action == .delete
						? "Remove \(draft.title) from Sonarr? This removes the configuration, not downloads."
						: "Sonarr may contact external services or send notifications. Tests alone do not save changes.")
			}
		}
	}
	@ViewBuilder private func forClient(_ key: String) -> some View {
		if type.supports(key, resource: draft.resource) { flag(key, type.label(key)) }
	}
	func string(_ key: String) -> Binding<String> {
		Binding(get: { draft.resource[key].string }, set: { draft.resource[key] = .text($0) })
	}
	func flag(_ key: String, _ title: String) -> some View {
		Toggle(title, isOn: Binding(get: { draft.resource[key].enabled }, set: { draft.resource[key] = .flag($0) }))
	}
	private func submit(_ action: Client.ProviderOperation) async {
		guard !busy, !uncertain || action == .test else { return }
		if (type == .indexer || type == .downloadclient) && action != .delete {
			guard (1...50).contains(draft.resource["priority"].integer ?? 0),
				(draft.resource["seasonSearchMaximumSingleEpisodeAge"].integer ?? 0) >= 0
			else {
				message = "Check priority and episode age."
				return
			}
		}
		busy = true
		defer { busy = false }
		do {
			try await client.submitProvider(draft, type: type, operation: action)
			if action == .test { message = "Test passed. Changes have not been saved." } else { dismiss() }
		} catch Failure.validation(let failures) {
			let names = Set(failures.map { $0.propertyName.lowercased() })
			let labels = draft.fields.filter { names.contains($0.fieldName.lowercased()) }.map(\.labelText)
			message =
				"Sonarr reported validation issues. "
				+ (labels.isEmpty ? "Review the configuration." : labels.joined(separator: ", "))
		} catch {
			uncertain = action != .test
			message =
				uncertain
				? "Change not verified. Close and reload before retrying." : "Test failed. Check the provider settings."
		}
	}
}
