import CommonUI
import SwiftUI
import TautulliAPI

struct AudienceRows<Row: Identifiable & Decodable & Sendable, Content: View>: View {
	let fetch: @MainActor (Int) async throws -> AudiencePage<Row>
	@ViewBuilder let content: (Row) -> Content
	@State private var rows: [Row] = []
	@State private var offset = 0
	@State private var more = true
	@State private var loading = true
	@State private var request = UUID()
	@State private var problem: Problem?

	var body: some View {
		List {
			ForEach(rows, content: content)
			if loading {
				ProgressView("Loading records")
			} else if more {
				Button(rows.isEmpty ? "Retry" : "Load More") { next() }
			} else if rows.isEmpty {
				ContentUnavailableView("No records", systemImage: "clock")
			}
		}
		.panel(item: $problem) { error in
			ErrorPanelCard(error: error, primaryButtonTitle: "Retry") { next() }
		}
		.task(id: request) {
			guard loading else { return }
			do {
				let page = try await fetch(offset)
				guard !Task.isCancelled else { return }
				var seen = Set(rows.map(\.id))
				let fresh = page.rows.filter { seen.insert($0.id).inserted }
				let nextOffset = offset + page.rows.count
				let hasMore = page.hasMore(after: nextOffset)
				guard !fresh.isEmpty || !hasMore else { throw TautulliError.malformed }
				rows += fresh
				offset = nextOffset
				more = hasMore
			} catch {
				guard !Task.isCancelled else { return }
				problem = Problem(error)
			}
			loading = false
		}
	}

	private func next() {
		problem = nil
		loading = true
		request = UUID()
	}
}

struct AudienceAccess: View {
	let client: TautulliClient
	let user: AudienceViewer
	let logins: Bool
	let lock: AudienceView.Lock

	var body: some View {
		AudienceRows {
			try await client.audienceAccess(user.id, logins: logins, start: $0)
		} content: { event in
			VStack(alignment: .leading, spacing: 8) {
				Text(user.name).font(.headline)
				Text(event.device ?? "Unknown device")
				if let date = event.date { Text(date.formatted()) }
				if let plays = event.plays { Text("\(plays) plays") }
				if let address = event.address {
					Text(address).monospaced()
					if TautulliClient.audiencePublicAddress(address) {
						AudienceLookup(client: client, lock: lock, address: address).id(address)
					} else {
						Text("Lookup unavailable for local or reserved addresses.").foregroundStyle(.secondary)
					}
				} else {
					Text("Address unavailable")
				}
			}
		}
		.navigationTitle(logins ? "Dashboard Sign-ins" : "Playback Addresses")
		.toolbar { Button("Hide", systemImage: "lock") { lock.hide() } }
	}

	@MainActor @Observable
	final class Lookup {
		struct Proposal {
			let address: String
			let ownership: Bool
			let generation: UUID
		}

		var proposal: Proposal?
		private(set) var loading = false
		private(set) var result: String?
		var problem: Problem?

		func propose(_ address: String, ownership: Bool, lock: AudienceView.Lock) {
			guard lock.revealed, !loading, TautulliClient.audiencePublicAddress(address) else { return }
			proposal = Proposal(address: address, ownership: ownership, generation: lock.generation)
		}

		func perform(lock: AudienceView.Lock, fetch: @MainActor (String, Bool) async throws -> String?) async {
			guard let intent = proposal else { return }
			proposal = nil
			guard lock.revealed, intent.generation == lock.generation, !Task.isCancelled else { return }
			loading = true
			result = nil
			defer { loading = false }
			do {
				let value = try await fetch(intent.address, intent.ownership)
				guard intent.generation == lock.generation, !Task.isCancelled else { return }
				let label = intent.ownership ? "Approximate network owner" : "Approximate location"
				result = "\(label): \(value ?? "Unavailable")"
			} catch {
				guard intent.generation == lock.generation, !Task.isCancelled else { return }
				problem = Problem(error)
			}
		}
	}
}

private struct AudienceLookup: View {
	let client: TautulliClient
	let lock: AudienceView.Lock
	let address: String
	@State private var lookup = AudienceAccess.Lookup()

	var body: some View {
		VStack(alignment: .leading, spacing: 10) {
			if let proposal = lookup.proposal {
				Text("Tautulli may send this IP address to an external provider. Results are approximate.")
				Button(proposal.ownership ? "Allow Ownership Lookup Once" : "Allow Location Lookup Once") {
					Task {
						await lookup.perform(lock: lock) { try await client.audienceLookup($0, ownership: $1) }
					}
				}
				Button("Cancel", role: .cancel) { lookup.proposal = nil }
			} else if lookup.loading {
				ProgressView("Looking up address")
			} else {
				if let result = lookup.result { Text(result) }
				Button("Look Up Location") { lookup.propose(address, ownership: false, lock: lock) }
				Button("Look Up Ownership") { lookup.propose(address, ownership: true, lock: lock) }
			}
		}
		.buttonStyle(.borderless)
		.panel(item: $lookup.problem) { error in
			ErrorPanelCard(error: error, primaryButtonTitle: "Dismiss") { lookup.problem = nil }
		}
	}
}
