import SonarrAPI
import SwiftUI

struct RemoveShows: View {
	let library: Library
	let shows: [Series]
	@State private var options = Removal()
	@State private var review = false
	@State private var erase = false
	@State private var busy = false
	@State private var results: [Int: String] = [:]
	var body: some View {
		Form {
			Section(library.serverName) {
				ForEach(shows) { show in
					VStack(alignment: .leading) {
						Text(show.title).font(.headline)
						Text(show.path ?? "Unknown path")
						if let size = show.statistics?.sizeOnDisk { Text(size, format: .byteCount(style: .file)) }
						if let result = results[show.id] { Text(result).bold() }
					}
				}
			}
			if results.isEmpty {
				Toggle("Delete files from disk", isOn: $options.files)
				Toggle("Exclude from import lists", isOn: $options.exclude)
				Text("Without an exclusion, a synced list may add the series again.")
				Button("Remove \(shows.count) Series", role: .destructive) { review = true }
			} else {
				Text("Check the server for file deletion results. Return to the library to make another selection.")
			}
			if busy { ProgressView() }
		}.navigationTitle("Remove Series").disabled(busy).interactiveDismissDisabled(busy)
			.confirmationDialog("Remove from \(library.serverName)?", isPresented: $review, titleVisibility: .visible) {
				Button(options.files ? "Continue to File Deletion" : "Remove and Keep Files", role: .destructive) {
					if options.files { erase = true } else { Task { await submit() } }
				}
			}.alert("Permanently delete files for \(shows.count) series?", isPresented: $erase) {
				Button("Cancel", role: .cancel) {}
				Button("Delete Files", role: .destructive) { Task { await submit() } }
			}
	}
	private func submit() async {
		guard !busy, results.isEmpty else { return }
		busy = true
		defer { busy = false }
		try? await library.client.removeSeries(shows, options: options)
		await library.refresh()
		library.monitoringRevision = UUID(); library.activityRevision = UUID()
		let excluded: [Exclusion]? = try? await library.client.get("importlistexclusion")
		for show in shows {
			if library.problem != nil || library.shows == nil {
				results[show.id] = "Removal not verified"
			} else if library.shows?.contains(where: { $0.id == show.id }) == true {
				results[show.id] = "Still in library"
			} else if options.exclude && excluded?.contains(where: { $0.tvdbId == show.tvdbId }) != true {
				results[show.id] = "Absent · exclusion not verified"
			} else {
				results[show.id] = "No longer in library"
			}
		}
	}
}
