import CommonUI
import MagnesiumModule
import SwiftUI
import TautulliAPI

struct ActivityView: View {
	@Environment(IntegrationStore.self) private var integrations
	@Environment(\.scenePhase) private var phase
	@State private var combined = false
	@State private var visible = false
	@State private var destination: Selection?
	let session: ServerSession
	let directory: ServerDirectory
	let name: String

	private struct Selection: Identifiable, Hashable {
		static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
		func hash(into hasher: inout Hasher) { hasher.combine(id) }
		let id = UUID()
		let server: ServerSession
		let generation: UUID
		let stream: LiveStream
		let name: String
	}

	private var servers: [Integration] {
		integrations.installed.filter { $0.definition.id == "tautulli" }
	}

	var body: some View {
		let displayed = servers.filter { combined || $0.id == session.id }
		let active = visible && phase == .active && destination == nil
		List {
			if servers.count > 1 {
				Picker("Activity", selection: $combined) {
					Text("This Server").tag(false)
					Text("All Servers").tag(true)
				}.pickerStyle(.segmented)
				if combined {
					CombinedSummary(servers: servers.map { directory.session($0.id) })
				}
			}
			ForEach(displayed) { item in
				let server = directory.session(item.id)
				ActivitySection(server: server, name: item.name, active: active) { stream in
					destination = Selection(server: server, generation: server.generation, stream: stream, name: item.name)
				}
				.id(server.generation)
			}
		}
		.onAppear { visible = true }
		.onDisappear { visible = false }
		.background {
			if active {
				ForEach(displayed) { item in
					let server = directory.session(item.id)
					Color.clear.task(id: server.generation) {
						guard server.isConfigured else { return }
						let client = server.client
						await server.feed.poll { try await client?.activity() ?? .demo }
					}
				}
			}
		}
		.navigationTitle(combined ? "All Servers" : name)
		.navigationDestination(item: $destination) { selection in
			if selection.server.generation == selection.generation {
				StreamDetail(stream: selection.stream, client: selection.server.client, name: selection.name) {
					selection.server.generation == selection.generation && destination?.id == selection.id
				}
			} else {
				ContentUnavailableView("Connection changed", systemImage: "network.slash")
			}
		}
		.privacySensitive()
	}
}

private struct CombinedSummary: View {
	let servers: [ServerSession]

	var body: some View {
		let live = servers.filter { !$0.isDemo }
		let current = live.compactMap { $0.feed.stale ? nil : $0.feed.value }
		let bandwidth = current.compactMap(\.bandwidth)
		if !live.isEmpty {
			VStack(alignment: .leading, spacing: 6) {
				Text("\(current.count) of \(live.count) servers reporting").font(.headline)
				if !current.isEmpty {
					Text("\(current.map(\.sessions.count).reduce(0, +)) active streams")
					if bandwidth.count == current.count {
						Text("\(bandwidth.map(Double.init).reduce(0, +).formatted()) kbps")
					}
				}
				if current.count < live.count {
					Text("Partial results · stale or unavailable servers excluded").font(.caption)
				}
				if live.count < servers.count { Text("Demo streams excluded").font(.caption) }
			}
		}
	}
}

private struct ActivitySection: View {
	let server: ServerSession
	let name: String
	let active: Bool
	let select: (LiveStream) -> Void

	var body: some View {
		let feed = server.feed
		Section {
			if let client = server.client {
				NavigationLink {
					AudienceView(client: client) { HistoryView(client: client, name: name) }
				} label: {
					Label("Playback History", systemImage: "clock.arrow.circlepath")
				}
				NavigationLink {
					AudienceView(client: client)
				} label: {
					Label("Viewers and Access", systemImage: "person.2.badge.key")
				}
				NavigationLink {
					AudienceView(client: client) { LibraryBrowserView(client: client, connection: server.connection) }
				} label: {
					Label("Libraries and Media", systemImage: "books.vertical")
				}
				NavigationLink {
					AudienceView(client: client) { AnalyticsView(client: client, installationID: server.id) }
				} label: {
					Label("Playback Analytics", systemImage: "chart.bar")
				}
				NavigationLink {
					DiagnosticsView(client: client)
				} label: {
					Label("Health and Delivery", systemImage: "waveform.path.ecg")
				}
				let generation = server.generation
				DisclosureGroup("Reports and Administration") {
					NavigationLink("Reports") {
						AudienceView(client: client) {
							ReportsView(client: client, operations: server.operations) { server.generation == generation }
						}
					}
					NavigationLink("Administration") {
						AudienceView(client: client) {
							AdministrationView(client: client, operations: server.operations) { server.generation == generation }
						}
					}
				}
				MonitorControls(monitor: feed.monitor, select: select)
			}
			if let problem = server.storageProblem {
				ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") { server.restore() }
			} else if !server.isConfigured {
				Text("Not configured").foregroundStyle(.secondary)
			} else {
				if let problem = feed.problem {
					ErrorPanelCard(error: problem, primaryButtonTitle: "Retry") { feed.wake() }
				}
				if let activity = feed.value {
					if feed.stale { Label("Last known activity", systemImage: "clock") }
					if let bandwidth = activity.bandwidth {
						LabeledContent("Total bandwidth", value: "\(bandwidth.formatted()) kbps")
					}
					if activity.sessions.isEmpty {
						Label("No active streams", systemImage: "play.slash").foregroundStyle(.secondary)
					}
					ForEach(activity.sessions) { stream in
						Button {
							select(stream)
						} label: {
							StreamRow(stream: stream)
						}.buttonStyle(.plain)
							.contextMenu {
								if server.client != nil && !feed.stale {
									Button("Pin While Viewing Activity", systemImage: "pin") { feed.monitor.pin(stream) }
								}
							}
					}
				} else if feed.problem == nil {
					ProgressView("Loading activity")
				}
			}
		} header: {
			HStack {
				Text(server.isDemo ? "\(name) · Demo" : name)
				Spacer()
				if server.client != nil {
					Button("Refresh \(name)", systemImage: "arrow.clockwise") { feed.wake() }
						.labelStyle(.iconOnly).disabled(feed.loading || !active)
				}
			}
		}
	}
}

private struct StreamRow: View {
	let stream: LiveStream
	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			Text(stream.title).font(.headline)
			Text("\(stream.viewer) · \(stream.player)")
			Text("\(stream.state.capitalized) · \(stream.decision)").font(.subheadline)
			if let progress = stream.progress { ProgressView(value: progress) }
			HStack {
				Text(stream.location)
				if let bandwidth = stream.bandwidth { Text("\(bandwidth.formatted()) kbps") }
			}.font(.caption).foregroundStyle(.secondary)
		}.accessibilityElement(children: .combine).padding(.vertical, 4)
	}
}
