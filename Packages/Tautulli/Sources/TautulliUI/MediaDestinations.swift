import MagnesiumModule
import SwiftUI
import TautulliAPI

struct MediaDestinations: View {
	@Environment(IntegrationStore.self) private var store
	let client: TautulliClient
	let key: String

	var body: some View {
		NavigationLink("Open Matching Item") {
			List {
				BrowserRead {
					try await client.mediaMatch(key)
				} content: { match in
					BrowserRead {
						try await client.plexDestination(match)
					} content: { url in
						if let url { Link("Open in Plex", destination: url) }
					}
					if let movie = match.movie {
						targets("radarr", reference: .movie(tmdb: movie))
					} else if let series = match.series, let season = match.season, let episode = match.episode {
						targets("sonarr", reference: .episode(seriesTVDB: series, season: season, episode: episode))
					} else {
						Text("No unambiguous provider identifier. Titles alone cannot identify a match.")
					}
				}
			}.navigationTitle("Matching Item")
		}
	}

	@ViewBuilder private func targets(_ type: String, reference: MediaReference) -> some View {
		let options = store.installed.filter { $0.definition.id == type }
		Section {
			if options.isEmpty { Text("No matching integration installed.") }
			ForEach(options) { installation in
				NavigationLink {
					let active = store.installed.first { $0.id == installation.id }
					if let view = active?.mediaDestination(for: reference) {
						view
					} else {
						ContentUnavailableView("Installation unavailable", systemImage: "network.slash")
					}
				} label: {
					Text("\(installation.name) · \(installation.id.uuidString.prefix(6))")
				}
			}
		} header: {
			Text("Check an installation")
		} footer: {
			Text("A provider ID identifies the title, not a particular file or edition.")
		}
	}
}
