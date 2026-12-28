import SonarrAPI
import SwiftUI

struct ExternalReleaseView: View {
	let library: Library
	@State private var draft = ExternalRelease()
	@State private var match: ParsedRelease?
	@State private var message: String?
	@State private var busy = false
	@State private var confirming = false
	@State private var submitted = false
	@State private var indexers: [Named] = []
	@State private var clients: [DestinationClient] = []

	var body: some View {
		Form {
			if let message { Section { Text(message).accessibilityAddTraits(.isHeader) } }
			Section("Identify Release") {
				TextField("Release title", text: $draft.title).autocorrectionDisabled()
				TextField("Server path (optional)", text: $draft.path).autocorrectionDisabled()
				Button("Preview Match") { run(push: false) }.disabled(!draft.canParse)
				if let match {
					Text(match.series?.title ?? "No series match").font(.headline)
					if let title = match.parsedEpisodeInfo?.seriesTitle { Text(title) }
					if let quality = match.parsedEpisodeInfo?.quality?.quality?.name { Text(quality) }
					if let episodes = match.episodes, !episodes.isEmpty {
						ForEach(episodes) { Text($0.activityTitle(type: match.series?.seriesType)) }
					} else {
						Text("No episodes matched")
					}
				}
			}.disabled(submitted)
			if !submitted {
				Section {
					Picker("Protocol", selection: $draft.torrent) {
						Text("Torrent").tag(true)
						Text("Usenet").tag(false)
					}
					#if os(tvOS)
						Text(draft.published.formatted())
					#else
						DatePicker("Published", selection: $draft.published)
					#endif
					SecureField("Download or magnet URL", text: $draft.link)
					Picker("Indexer", selection: $draft.indexer) {
						Text("Automatic").tag(Int?.none)
						ForEach(indexers.compactMap(\.id), id: \.self) { id in
							Text(indexers.first { $0.id == id }?.name ?? "#\(id)").tag(Optional(id))
						}
					}
					Picker("Download client", selection: $draft.client) {
						Text("Automatic").tag(Int?.none)
						ForEach(clients.filter { $0.enable && $0.protocol == (draft.torrent ? "torrent" : "usenet") }) {
							Text($0.name).tag(Optional($0.id))
						}
					}
				} header: {
					Text("Submit to Sonarr")
				} footer: {
					Text(
						"Preview uses the path if set. Submit uses the title. Sonarr may log URLs. Avoid sensitive links."
					)
				}
				Button("Submit Release") { confirming = true }.disabled(!draft.valid).buttonStyle(.borderedProminent)
			} else {
				Button("New Release") {
					draft = ExternalRelease(); match = nil; message = nil; submitted = false
				}
			}
			if busy { ProgressView() }
		}.disabled(busy)
			.navigationTitle("External Release")
			.onChange(of: draft.title) { match = nil }
			.onChange(of: draft.path) { match = nil }
			.onChange(of: draft.torrent) { draft.client = nil }
			.confirmationDialog("Submit to \(library.serverName)?", isPresented: $confirming, titleVisibility: .visible) {
				Button("Submit Release") { run(push: true) }
			} message: {
				Text("Sonarr may start downloading \(draft.title) immediately and log the link.")
			}
			.task {
				indexers = (try? await library.client.get("indexer")) ?? []
				clients = (try? await library.client.get("downloadclient")) ?? []
			}
	}
	private func run(push: Bool) {
		guard !busy, !submitted else { return }
		busy = true
		message = nil
		match = nil
		let request = draft
		if push { submitted = true; draft.link = "" }
		Task {
			defer { busy = false }
			do {
				if push {
					let result = try await library.client.pushRelease(request)
					message = "Sonarr: \(result.rawValue)"
					library.activityRevision = UUID()
				} else {
					match = try await library.client.parseRelease(request)
				}
			} catch Failure.validation { message = "Sonarr rejected the input." } catch {
				message =
					push
					? "Submission not confirmed. Check Queue and History before trying again."
					: "Preview unavailable. Check the title or path."
			}
		}
	}
}
