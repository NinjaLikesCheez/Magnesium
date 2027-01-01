import CommonUI
import SwiftUI
import TautulliAPI

func watchTime(_ seconds: Int) -> String {
	Duration.seconds(seconds).formatted(
		.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
}

struct BrowserRead<Value: Sendable, Content: View>: View {
	let fetch: @MainActor () async throws -> Value
	@ViewBuilder let content: (Value) -> Content
	@State private var value: Value?
	@State private var problem: Problem?
	@State private var request = UUID()

	var body: some View {
		if let value {
			content(value)
		} else if let problem {
			ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") {
				self.problem = nil
				request = UUID()
			}
		} else {
			ProgressView("Loading details").task(id: request) {
				do {
					let result = try await fetch()
					if !Task.isCancelled { value = result }
				} catch {
					if !Task.isCancelled { problem = Problem(error) }
				}
			}
		}
	}
}

struct BrowserStatsLink: View {
	let client: TautulliClient
	let key: String
	let kind: String?

	var body: some View {
		NavigationLink("Viewing Statistics") {
			List {
				Section("Watch time") { stats(viewers: false) }
				Section("Viewers") { stats(viewers: true) }
			}.navigationTitle("Viewing Statistics").privacySensitive()
		}
	}

	private func stats(viewers: Bool) -> some View {
		BrowserRead {
			try await client.browserStats(key: key, kind: kind, viewers: viewers)
		} content: { rows in
			if rows.isEmpty { Text("No recorded plays") }
			ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
				VStack(alignment: .leading) {
					if viewers {
						Text(row.viewer ?? "Unknown viewer")
					} else if let days = row.days {
						Text(days == 0 ? "All retained history" : "Last \(days) days")
					}
					if let plays = row.plays { Text(plays == 0 ? "No recorded plays" : "Plays: \(plays)") }
					if let seconds = row.seconds { Text(watchTime(seconds)).foregroundStyle(.secondary) }
				}
			}
		}
	}
}
