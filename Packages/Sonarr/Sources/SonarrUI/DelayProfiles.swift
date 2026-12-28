import SonarrAPI
import SwiftUI

struct DelayProfiles: View {
	let client: Client
	let server: String
	@State private var profiles = ServerSnapshot<[DelayRule]>()
	@State private var tags: [Named] = []
	@State private var editing: DelayRule?
	@State private var busy = false
	@State private var message: String?
	var body: some View {
		List {
			Text("The first matching tagged profile applies. The untagged fallback covers all other series.")
			if let message { Text(message) }
			ServerSection(title: "Priority", snapshot: profiles, refresh: refresh) { rules in
				ForEach(rules) { rule in
					HStack {
						Button {
							editing = rule
						} label: {
							VStack(alignment: .leading) {
								Text(label(rule)).font(.headline)
								Text("Prefer \(rule.preferredProtocol.capitalized)").foregroundStyle(.secondary)
							}
						}.buttonStyle(.plain)
						Spacer()
						if let id = rule.id, !rule.fallback {
							Menu("Move", systemImage: "arrow.up.arrow.down") {
								Button("First") { Task { await move(id, nil) } }
								ForEach(rules.filter { !$0.fallback && $0.id != id }) { other in
									Button("After " + label(other)) { Task { await move(id, other.id) } }
								}
							}
						}
					}
				}
			}
			Button("Add Delay Profile") { editing = DelayRule() }.disabled(profiles.value == nil)
		}.disabled(busy)
			.task { await refresh() }
			.refreshable { await refresh() }
			.navigationTitle("Delay Profiles")
			.sheet(
				item: $editing, onDismiss: { Task { await refresh() } },
				content: { item in
					DelayForm(
						client: client, server: server, tags: tags, rules: profiles.value ?? [], original: item, draft: item)
				})
	}
	private func label(_ rule: DelayRule) -> String {
		if rule.fallback { return "Fallback" }
		return rule.tags.sorted().map { id in tags.first { $0.id == id }?.label ?? "#\(id)" }.joined(separator: ", ")
	}
	private func refresh() async {
		await profiles.refresh { try await client.delayRules() }
		tags = (try? await client.tags()) ?? []
	}
	private func move(_ id: Int, _ after: Int?) async {
		guard !busy else { return }
		busy = true
		message = nil
		do { try await client.reorderDelay(id, after: after) } catch {
			message = "Move not confirmed. Check the refreshed order."
		}
		await refresh()
		busy = false
	}
}

private struct DelayForm: View {
	let client: Client
	let server: String
	let tags: [Named]
	let rules: [DelayRule]
	let original: DelayRule
	@State var draft: DelayRule
	@State private var deleting = false
	@State private var sending = false
	@State private var message: String?
	@State private var uncertain = false
	@Environment(\.dismiss) private var dismiss
	var body: some View {
		NavigationStack {
			Form {
				if let message { Text(message) }
				if !draft.fallback { TagPicker(tags: tags, selection: $draft.tags, source: client) }
				Section("Protocols") {
					Toggle("Usenet", isOn: $draft.enableUsenet)
					if draft.enableUsenet { input("Usenet minutes", $draft.usenetDelay) }
					Toggle("Torrent", isOn: $draft.enableTorrent)
					if draft.enableTorrent { input("Torrent minutes", $draft.torrentDelay) }
					Picker("Prefer", selection: $draft.preferredProtocol) {
						Text("Usenet").tag("usenet")
						Text("Torrent").tag("torrent")
					}
				}
				Section("Bypass delay") {
					Toggle("Highest quality", isOn: $draft.bypassIfHighestQuality)
					Toggle("Minimum custom format score", isOn: $draft.bypassIfAboveCustomFormatScore)
					if draft.bypassIfAboveCustomFormatScore { input("Minimum score", $draft.minimumCustomFormatScore) }
				}
				if let problem = draft.problem(in: rules) { Text(problem).foregroundStyle(.red) }
				Button("Save Profile") { Task { await change(false) } }
					.disabled(uncertain || draft.problem(in: rules) != nil).buttonStyle(.borderedProminent)
				if original.id != nil && !original.fallback {
					Button("Delete Profile", role: .destructive) { deleting = true }.disabled(uncertain)
				}
			}
			.navigationTitle("Delay Profile")
			.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
			.disabled(sending).interactiveDismissDisabled(sending)
			.confirmationDialog("Delete this profile on \(server)?", isPresented: $deleting, titleVisibility: .visible) {
				Button("Delete Profile", role: .destructive) { Task { await change(true) } }
			} message: {
				Text("Matching series will use the next applicable delay profile.")
			}
		}
	}
	private func input(_ label: String, _ number: Binding<Int>) -> some View {
		HStack {
			Text(label); TextField(label, value: number, format: .number).multilineTextAlignment(.trailing)
		}
	}
	private func change(_ delete: Bool) async {
		guard !sending, !uncertain else { return }
		sending = true
		defer { sending = false }
		do { try await client.saveDelay(draft, original: original, delete: delete); dismiss() } catch Failure.validation {
			message = "Sonarr rejected the profile. Check the protocols, delays and tags."
		} catch { uncertain = true; message = "Change not verified. Close and check the refreshed profiles." }
	}
}
