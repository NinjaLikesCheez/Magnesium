import CommonUI
import SwiftUI
import TautulliAPI

struct AnalyticsPlays: View {
	let client: TautulliClient
	let scope: AnalyticsHistory
	let label: String

	var body: some View {
		BrowserRead {
			try await scope.resolved(client: client)
		} content: { resolved in
			Results(client: client, scope: resolved, label: label)
		}
		.navigationTitle("Related Plays")
		.privacySensitive()
	}

	private struct Results: View {
		let client: TautulliClient
		let scope: AnalyticsHistory
		let label: String
		@State private var model: HistoryView.Model

		init(client: TautulliClient, scope: AnalyticsHistory, label: String) {
			self.client = client
			self.scope = scope
			self.label = label
			_model = State(initialValue: HistoryView.Model(query: scope.query))
		}

		var body: some View {
			List {
				Section {
					Text(label).font(.headline)
					if scope.unsupported {
						Text("No exact history filter for this bucket. Other plays are included.")
					}
					if scope.peak {
						Text("Starts on this day cannot reconstruct a peak. Streams may have started before midnight.")
					}
					Text("Server dates use play starts. Rolling totals may include earlier starts or repeat plays.")
					Text("Times shown in \(TimeZone.current.identifier)").foregroundStyle(.secondary)
				}.font(.subheadline)
				ForEach(model.rows) { play in
					NavigationLink {
						PlayDetail(client: client, play: play, stream: nil)
					} label: {
						VStack(alignment: .leading) {
							Text(play.title).font(.headline)
							Text("\(play.viewer) · \(play.player)")
							if let date = play.date { Text(date.formatted()) }
							if let decision = play.details.decision { Text(decision) }
						}.font(.subheadline)
					}
				}
				if model.loading {
					ProgressView("Loading plays")
				} else if model.problem == nil {
					if model.rows.isEmpty { Text("No matching recorded plays") }
					if model.hasMore { Button("Load More") { model.next() } }
				}
			}
			.task(id: model.requestID) { [request = model.requestID] in
				await model.load(request) { _, start in try await client.analyticsHistory(scope, start: start) }
			}
			.panel(item: $model.problem) { problem in
				ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") { model.next() }
			}
		}
	}
}
