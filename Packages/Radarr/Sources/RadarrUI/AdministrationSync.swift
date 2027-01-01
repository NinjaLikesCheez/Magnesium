import RadarrAPI
import SwiftUI

protocol AdministrationCommand: Sendable {
	var id: Int { get }
	var active: Bool { get }
	var statusLabel: String { get }
	static func status(_ client: RadarrClient, id: Int) async throws -> Self
}

extension ServiceProviderSync: AdministrationCommand {
	var statusLabel: String { state }
	static func status(_ client: RadarrClient, id: Int) async throws -> Self {
		try await client.providerSyncStatus(id)
	}
}

extension ListServiceSync: AdministrationCommand {
	var statusLabel: String { state.rawValue }
	static func status(_ client: RadarrClient, id: Int) async throws -> Self {
		try await client.listSyncStatus(id)
	}
}

@MainActor @Observable final class AdministrationSync {
	let rss = Track<ServiceProviderSync>()
	let lists = Track<ListServiceSync>()

	@MainActor @Observable final class Track<Job: AdministrationCommand> {
		private(set) var revision = UUID()
		private(set) var command: Job?
		private(set) var submitting = false
		private(set) var checking = false
		private(set) var statusUnknown = false
		var available: Bool { !submitting && !checking && !statusUnknown && command?.active != true }
		var acknowledgement: UUID? { statusUnknown && !checking ? revision : nil }

		// Reserve in the final write authorization, after network preflight and credential resolution.
		func begin(_ reviewed: UUID?, owner: UUID) -> Bool {
			guard available, revision == reviewed else { return false }
			revision = owner
			submitting = true
			command = nil
			return true
		}

		func finish(_ owner: UUID, command: Job?, uncertain: Bool) {
			guard submitting, owner == revision else { return }
			submitting = false
			self.command = command
			statusUnknown = uncertain && command == nil
		}

		func check(_ session: RadarrSession) async {
			let sync = session.administrationSync
			let generation = session.generation
			// A queued button task can retain an old track after the session switches servers.
			// Check ownership before sending its command ID; the generation check covers changes during I/O.
			guard self === sync.rss || self === sync.lists, !checking, let command, command.active else { return }
			checking = true
			revision = UUID()
			defer { checking = false }
			let status = try? await session.withClient { try await Job.status($0, id: command.id) }
			guard generation == session.generation, session.administrationSync === sync else { return }
			if let status { self.command = status }
			statusUnknown = status == nil
		}

		func acknowledge(_ id: UUID) {
			guard acknowledgement == id else { return }
			revision = UUID()
			command = nil
			statusUnknown = false
		}
	}
}

struct AdministrationSyncStatus<Job: AdministrationCommand>: View {
	let session: RadarrSession
	let track: AdministrationSync.Track<Job>
	let title: String

	var body: some View {
		if track.submitting { ProgressView("Requesting \(title)") }
		if let job = track.command {
			LabeledContent("\(title) #\(job.id)", value: job.statusLabel)
			if job.active {
				Button("Check \(title) Status") { Task { await track.check(session) } }.disabled(track.checking)
			}
		}
		if let id = track.acknowledgement {
			Text("Status unknown. Check Radarr before allowing another sync. This does not cancel the original request.")
			Button("I’ve checked Radarr — allow another sync") { track.acknowledge(id) }
		}
	}
}
