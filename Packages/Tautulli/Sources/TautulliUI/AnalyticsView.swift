import CommonUI
import SwiftUI
import TautulliAPI

public struct AnalyticsView: View {
	private let client: TautulliClient
	private let installationID: UUID

	public init(client: TautulliClient, installationID: UUID) {
		self.client = client
		self.installationID = installationID
	}

	public var body: some View {
		Dashboard(client: client, installationID: installationID).id(installationID)
	}

	@MainActor @Observable
	final class Model {
		private let defaults: UserDefaults
		private let key: String
		var cards: [AnalyticsCard] {
			didSet { defaults.set(cards.map(\.rawValue), forKey: key) }
		}

		init(installationID: UUID, defaults: UserDefaults = .standard) {
			self.defaults = defaults
			let key = "tautulli.analytics.cards.\(installationID.uuidString)"
			self.key = key
			var seen = Set<AnalyticsCard>()
			cards =
				defaults.stringArray(forKey: key)?.compactMap(AnalyticsCard.init(rawValue:))
				.filter { seen.insert($0).inserted } ?? [.movies, .television, .users, .platforms]
		}
	}
}

private struct Dashboard: View {
	let client: TautulliClient
	@State private var model: AnalyticsView.Model
	@State private var days = 30
	@State private var library = ""
	@State private var duration = false
	@State private var revision = UUID()

	init(client: TautulliClient, installationID: UUID) {
		self.client = client
		_model = State(initialValue: AnalyticsView.Model(installationID: installationID))
	}

	var body: some View {
		List {
			Section {
				Picker("Period", selection: $days) {
					ForEach([7, 30, 90], id: \.self) { Text("Last \($0) days").tag($0) }
				}
				NavigationLink("Usage Charts") { AnalyticsCharts(client: client, days: days) }
			} footer: {
				Text("Charts cover all libraries. Monthly charts always show the last 12 months.")
			}
			Section {
				BrowserRead {
					try await client.historyOptions(libraries: true)
				} content: { options in
					Picker("Library", selection: $library) {
						Text("All libraries").tag("")
						ForEach(options) { Text($0.name).tag($0.id) }
					}
				}
				Picker("Rank activity by", selection: $duration) {
					Text("Plays").tag(false)
					Text("Watch time").tag(true)
				}
				NavigationLink("Choose and Order Cards") { editor }
			} header: {
				Text("Rankings")
			} footer: {
				Text("Includes archived and repeat plays. Popularity counts unique viewers. Players are grouped by platform.")
			}
			if model.cards.isEmpty { Text("Choose a ranking card to get started.") }
			ForEach(model.cards, id: \.self) { card in
				Section(card.title) {
					BrowserRead {
						try await client.rankings(card, days: days, library: library, duration: duration)
					} content: { rows in
						if rows.isEmpty { Text("No plays in this period") }
						ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
							ranking(card, row: row)
						}
					}.id("\(revision)-\(days)-\(library)-\(duration)-\(card.rawValue)")
				}
			}
		}
		.navigationTitle("Analytics")
		.refreshable { revision = UUID() }
		.privacySensitive()
	}

	private var editor: some View {
		List {
			Section("Shown in order") {
				ForEach(model.cards, id: \.self) { card in
					Button("Hide \(card.title)", systemImage: "minus.circle") { model.cards.removeAll { $0 == card } }
				}
				.onMove { model.cards.move(fromOffsets: $0, toOffset: $1) }
			}
			Section("Available") {
				ForEach(AnalyticsCard.allCases.filter { !model.cards.contains($0) }, id: \.self) { card in
					Button(card.title, systemImage: "plus.circle") { model.cards.append(card) }
				}
			}
		}
		.environment(\.editMode, .constant(.active))
		.navigationTitle("Ranking Cards")
	}

	private func ranking(_ card: AnalyticsCard, row: AnalyticsRank) -> some View {
		let name =
			switch card {
			case .users: row.viewer
			case .platforms: row.platform
			default: row.title
			}
		let scope = row.history(card: card, library: library, days: days)
		return NavigationLink {
			AnalyticsPlays(client: client, scope: scope, label: name ?? card.title)
		} label: {
			VStack(alignment: .leading, spacing: 4) {
				Text(name ?? "Unknown").font(.headline)
				if card.popularity { Text("Unique viewers: \(row.viewers?.formatted() ?? "Unavailable")") }
				if !card.popularity && duration { Text("Watch time: \(row.seconds.map(watchTime) ?? "Unavailable")") }
				Text("Plays: \(row.plays?.formatted() ?? "Unavailable")")
				if !duration, let seconds = row.seconds { Text("Watch time: \(watchTime(seconds))") }
				if scope.unsupported { Text("Period history only — no exact filter").foregroundStyle(.secondary) }
			}.font(.subheadline)
		}
	}
}

private extension AnalyticsCard {
	var title: String {
		switch self {
		case .movies: "Most watched movies"
		case .television: "Most watched shows"
		case .music: "Most played artists"
		case .popularMovies: "Popular movies"
		case .popularTV: "Popular shows"
		case .popularMusic: "Popular artists"
		case .users: "Most active viewers"
		case .platforms: "Player platforms"
		}
	}
}
