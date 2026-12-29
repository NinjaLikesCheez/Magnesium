import SonarrAPI
import SwiftUI

struct SearchTarget: Identifiable {
	let id = UUID()
	let command: SearchCommand
	let label: String
}

struct EpisodeSearchButton: View {
	let jobs: Jobs
	let id: Int
	var body: some View {
		let command = SearchCommand.episodes([id])
		Button("Automatic Search", systemImage: "magnifyingglass") {
			Task { await jobs.submit(command) }
		}.disabled(jobs.busy(command)).actionProgress(jobs.busy(command), "Searching")
	}
}

extension View {
	func confirmSearch(_ target: Binding<SearchTarget?>, library: Library) -> some View {
		confirmationDialog(
			"Run Automatic Search?",
			isPresented: Binding(get: { target.wrappedValue != nil }, set: { if !$0 { target.wrappedValue = nil } }),
			titleVisibility: .visible, presenting: target.wrappedValue
		) { item in
			Button("Search") { Task { await library.jobs.submit(item.command) } }
				.disabled(library.jobs.busy(item.command))
			Button("Cancel", role: .cancel) {}
		} message: { item in
			Text("\(item.label) on \(library.serverName). Sonarr may start downloads immediately.")
		}
	}
}
