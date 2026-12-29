import SonarrAPI
import SwiftUI

struct GrabSheet: View {
	let item: Release
	let library: Library
	let scope: ReleaseScope
	let restart: () -> Void
	@Environment(\.dismiss) private var dismiss
	@State private var choices = GrabOptions()
	@State private var shows: [Series] = []
	@State private var episodes: [Episode] = []
	@State private var languages: [Named] = []
	@State private var qualities: [QualityOption] = []
	@State private var clients: [DestinationClient] = []
	@State private var loaded = false
	@State private var busy = false
	@State private var confirm = false
	@State private var result: String?
	@State private var notice: String?
	private var forced: Bool { item.downloadAllowed != true }
	private var ready: Bool {
		guard loaded, choices.complete, !busy, result == nil else { return false }
		if !choices.override { return !forced }
		return shows.contains { $0.id == choices.series } && choices.episodes.isSubset(of: episodes.map(\.id))
			&& qualities.contains { $0.quality.id == choices.quality }
			&& choices.languages.isSubset(of: languages.compactMap(\.id))
	}
	var body: some View {
		NavigationStack {
			Form {
				Section {
					Text(item.title).font(.headline)
					Text([item.indexer, item.quality?.quality?.name, item.protocol].compactMap { $0 }.joined(separator: " · "))
					ForEach(item.rejections ?? [], id: \.self) { Text($0).foregroundStyle(.orange) }
					if forced { Text("Sonarr requires a manual match before downloading.") }
					if let result { Text(result); Button("Search Again", action: restart) }
				}
				if result == nil {
					if loaded {
						Picker("Download Client", selection: $choices.client) {
							Text("Sonarr Default").tag(Int?.none)
							ForEach(clients) { Text($0.name).tag(Optional($0.id)) }
						}
						Toggle("Override Match", isOn: $choices.override).disabled(forced)
						if choices.override { match }
						if let notice { Text(notice) }
					} else {
						ProgressView("Checking options")
					}
				}
			}
			.disabled(busy)
			.navigationTitle("Review Download")
			.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(busy) } }
			.safeAreaInset(edge: .bottom) {
				if result == nil {
					Button {
						confirm = true
					} label: {
						Text(busy ? "Submitting…" : item.flagged || choices.override ? "Override and Download" : "Download")
							.frame(maxWidth: .infinity)
					}.buttonStyle(.borderedProminent).controlSize(.large).disabled(!ready).padding().background(.bar)
				}
			}
			.confirmationDialog("Download on \(library.serverName)?", isPresented: $confirm, titleVisibility: .visible) {
				Button(item.flagged || choices.override ? "Override and Download" : "Download") {
					guard ready else { return }
					busy = true
					Task { await submit() }
				}
				Button("Cancel", role: .cancel) {}
			} message: {
				Text(item.title + "\n" + (item.rejections ?? []).joined(separator: "\n"))
			}
			.task { await load() }
			.task(id: choices.series) {
				let id = choices.series
				episodes = []; choices.episodes = []
				guard let id else { return }
				do {
					let updated = try await library.client.episodes(id)
					guard !Task.isCancelled, id == choices.series else { return }
					episodes = updated
					var ids = Set(item.mappedEpisodeInfo?.map(\.id) ?? [])
					if case .episode(let series, let episode) = scope, series == id { ids = [episode] }
					choices.episodes = ids.intersection(updated.map(\.id))
				} catch { if !Task.isCancelled { notice = "Could not load episodes. Choose the series again." } }
			}
		}.interactiveDismissDisabled(busy)
	}
	@ViewBuilder private var match: some View {
		Picker("Series", selection: $choices.series) {
			Text("Choose Series").tag(Int?.none)
			ForEach(shows) { Text($0.title).tag(Optional($0.id)) }
		}
		Section("Episodes") {
			DisclosureGroup("Selected: \(choices.episodes.count)") {
				ForEach(episodes) { episode in
					Toggle(episode.activityTitle(type: nil), isOn: binding($choices.episodes, episode.id))
				}
			}
		}
		Picker("Quality", selection: $choices.quality) {
			Text("Choose Quality").tag(Int?.none)
			ForEach(qualities.compactMap(\.quality.id), id: \.self) { id in
				Text(qualities.first { $0.quality.id == id }?.quality.name ?? "#\(id)").tag(Optional(id))
			}
		}
		DisclosureGroup("Languages: \(choices.languages.count)") {
			ForEach(languages.compactMap(\.id), id: \.self) { id in
				Toggle(languages.first { $0.id == id }?.name ?? "#\(id)", isOn: binding($choices.languages, id))
			}
		}
	}
	private func binding(_ set: Binding<Set<Int>>, _ id: Int) -> Binding<Bool> {
		Binding(
			get: { set.wrappedValue.contains(id) },
			set: { enabled in
				if enabled { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
			})
	}
	private func load() async {
		choices.override = forced
		choices.series = scope.series ?? item.mappedSeriesId
		choices.quality = item.quality?.quality?.id
		choices.languages = Set(item.languages?.compactMap(\.id) ?? [])
		let client = library.client
		async let available: [DestinationClient]? = try? client.get("downloadclient")
		async let profiles: [QualityOption]? = try? client.get("qualitydefinition")
		async let list: [Named]? = try? client.get("language")
		async let series = try? client.series()
		clients = (await available ?? []).filter { $0.enable && $0.protocol == item.protocol }
		qualities = await profiles ?? []
		languages = await list ?? []
		shows = await series ?? []
		if shows.isEmpty || languages.isEmpty || qualities.isEmpty {
			notice = "Some override options are unavailable. Reopen to retry."
		}
		loaded = true
	}
	private func submit() async {
		defer { busy = false; library.activityRevision = UUID() }
		do {
			try await library.client.grab(item, scope: scope, options: choices)
			result = "Download submitted. Check Queue for progress."
		} catch Failure.path {
			result = "Release expired or unavailable. Search again and select a fresh result."
		} catch Failure.server(409) { result = "The indexer could not supply this release." } catch Failure.validation {
			result = "Sonarr rejected the match. Review the series, episodes and quality."
		} catch {
			let page = try? await library.client.queue(QueueFilter(), page: 1)
			result =
				page?.records.contains { $0.title == item.title } == true
				? "A matching release is in Queue. No retry was sent."
				: "Download not confirmed. Check Queue and History before retrying."
		}
	}
}
