import Common
import CommonUI
import LocalAuthentication
import SwiftUI
import TautulliAPI

public struct AudienceView: View {
	private let client: TautulliClient
	private var protectedContent: (() -> AnyView)?
	@Environment(\.scenePhase) private var phase
	@State private var lock = Lock()

	public init(client: TautulliClient) { self.client = client }

	init<Content: View>(client: TautulliClient, @ViewBuilder content: @escaping () -> Content) {
		self.client = client
		protectedContent = { AnyView(content()) }
	}

	public var body: some View {
		ContentUnavailableView {
			Label("Private Viewing Data", systemImage: "lock")
		} description: {
			Text("Authenticate on this device to see viewer identities, viewing habits and network addresses.")
		} actions: {
			Button("Unlock") {
				Task {
					await lock.unlock {
						let context = LAContext()
						guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
						let purpose = Bundle.main.object(forInfoDictionaryKey: "NSFaceIDUsageDescription")
						if context.biometryType == .faceID, purpose == nil {
							return false
						}
						return
							(try? await context.evaluatePolicy(
								.deviceOwnerAuthentication, localizedReason: "Reveal viewer profiles and access records."
							)) == true
					}
				}
			}.disabled(lock.pending || phase != .active)
		}
		.navigationTitle("Privacy")
		.panel(item: $lock.problem) { error in
			ErrorPanelCard(error: error, primaryButtonTitle: "Dismiss") { lock.problem = nil }
		}
		.fullScreenCover(isPresented: Binding(get: { lock.revealed }, set: { if !$0 { lock.hide() } })) {
			if lock.revealed {
				NavigationStack {
					if let protectedContent {
						protectedContent().toolbar {
							ToolbarItem(placement: .cancellationAction) { Button("Close") { lock.hide() } }
						}
					} else {
						AudienceDirectory(client: client, lock: lock)
					}
				}
				.privacySensitive()
				.opacity(phase == .active ? 1 : 0)
				.accessibilityHidden(phase != .active)
				.onChange(of: phase) { _, value in
					if value != .active { lock.hide() }
				}
			} else {
				Image(systemName: "lock")
			}
		}
		.onChange(of: phase) { _, value in
			// Authentication can temporarily make the scene inactive.
			if value == .background || (value == .inactive && lock.revealed) { lock.hide() }
		}
	}

	@MainActor @Observable
	final class Lock {
		private(set) var generation = UUID()
		private(set) var revealed = false
		private(set) var pending = false
		var problem: AuthenticationProblem?

		enum AuthenticationProblem: VisualError, Identifiable, Hashable {
			case denied
			var id: Self { self }
			var title: String { "Authentication Required" }
			var subtitle: String { "Check device security and try again." }
			var systemName: String { "lock" }
		}

		func unlock(_ authenticate: @MainActor () async -> Bool) async {
			guard !pending, !revealed else { return }
			let token = generation
			pending = true
			let allowed = await authenticate()
			guard generation == token else { return }
			pending = false
			revealed = allowed && !Task.isCancelled
			problem = revealed ? nil : .denied
		}

		func hide() {
			generation = UUID()
			revealed = false
			pending = false
			problem = nil
		}
	}
}

private struct AudienceDirectory: View {
	let client: TautulliClient
	let lock: AudienceView.Lock
	@State private var users: [AudienceViewer]?
	@State private var search = ""
	@State private var problem: Problem?
	@State private var request = UUID()

	var body: some View {
		List {
			if let users {
				let matches = users.filter { $0.matches(search) }
				if matches.isEmpty { ContentUnavailableView("No matching viewers", systemImage: "person") }
				ForEach(matches) { user in
					NavigationLink {
						AudienceProfile(client: client, user: user, lock: lock)
					} label: {
						Label {
							VStack(alignment: .leading) {
								Text(user.name).font(.headline)
								Text("#\(String(user.id))" + (user.archived ? " · Archived" : ""))
									.foregroundStyle(.secondary)
							}
						} icon: {
							Image(systemName: "person.crop.circle")
						}
					}
				}
			} else if problem == nil {
				ProgressView("Loading viewers")
			} else {
				Button("Retry") { request = UUID() }
			}
		}
		.navigationTitle("Viewers")
		.toolbar { Button("Hide", systemImage: "lock") { lock.hide() } }
		.searchable(text: $search, prompt: "Name, username or user ID")
		.task(id: request) { await load() }
		.refreshable { await load() }
		.panel(item: $problem) { error in
			ErrorPanelCard(error: error, primaryButtonTitle: "Retry") { request = UUID() }
		}
	}

	@State private var latest = UUID()
	private func load() async {
		let token = UUID()
		latest = token
		problem = nil
		do {
			let result = try await client.audience()
			guard latest == token, !Task.isCancelled else { return }
			users = result
		} catch {
			guard latest == token, !Task.isCancelled else { return }
			problem = Problem(error)
		}
	}
}

private struct AudienceProfile: View {
	let client: TautulliClient
	let user: AudienceViewer
	let lock: AudienceView.Lock
	@State private var periods: [AudienceStat]?
	@State private var players: [AudienceStat]?
	@State private var loaded = false
	@State private var request = UUID()

	var body: some View {
		List {
			Section {
				Text(user.name).font(.headline)
				if let username = user.username, username != user.name { Text(username) }
				Text("User #\(String(user.id))")
				if user.archived { Text("Archived") }
			}
			if user.hidden {
				Text("Playback history hidden")
			} else {
				Section("Playback") {
					summary(user.seconds, user.plays)
					LabeledContent("Last play", value: user.lastPlay ?? (user.plays == 0 ? "None" : "Unavailable"))
					if let date = user.lastSeen { Text(date.formatted()) }
					NavigationLink("Playback History") {
						AudienceRows {
							try await client.audienceHistory(user.id, start: $0)
						} content: { play in
							VStack(alignment: .leading) {
								Text(play.title).font(.headline)
								Text(play.player)
								if let date = play.date { Text(date.formatted()) }
							}
						}.navigationTitle("Playback History")
					}
				}
				if loaded { statistics } else { ProgressView("Loading statistics") }
			}
			Section("Device access") {
				ForEach([false, true], id: \.self) { logins in
					if logins || !user.hidden {
						NavigationLink(logins ? "Dashboard Sign-ins" : "Playback Addresses") {
							AudienceAccess(client: client, user: user, logins: logins, lock: lock)
						}
					}
				}
			}
		}
		.navigationTitle("Viewer")
		.toolbar { Button("Hide", systemImage: "lock") { lock.hide() } }
		.task(id: request) {
			guard !user.hidden else { return }
			async let times = try? client.audiencePeriods(user.id)
			async let habits = try? client.audiencePlayers(user.id)
			let result = await (times, habits)
			guard !Task.isCancelled else { return }
			(periods, players) = result
			loaded = true
		}
	}

	@ViewBuilder private var statistics: some View {
		Section("Watch time by period") {
			ForEach([1, 7, 30, 0], id: \.self) { days in
				let stat = periods?.first { $0.days == days }
				VStack(alignment: .leading) {
					Text(days == 0 ? "All time" : days == 1 ? "Last day" : "Last \(days) days").font(.headline)
					summary(stat?.seconds, stat?.plays)
				}
			}
		}
		Section("Preferred players") {
			if let players, !players.isEmpty {
				ForEach(players.indices, id: \.self) { index in
					let player = players[index]
					VStack(alignment: .leading) {
						Text(player.player ?? "Unknown player").font(.headline)
						summary(player.seconds, player.plays)
					}
				}
			} else {
				Text(players != nil && user.plays == 0 ? "No plays" : "Unavailable")
			}
		}
		if players == nil || periods == nil { Button("Retry Statistics") { request = UUID() } }
	}

	private func summary(_ seconds: Int?, _ plays: Int?) -> some View {
		let time = seconds.map { Duration.seconds($0).formatted(.time(pattern: .hourMinuteSecond)) }
		let count = plays.map { "\($0) plays" } ?? "Play count unavailable"
		return Text("\(time ?? "Watch time unavailable") · \(count)").font(.subheadline)
	}
}
