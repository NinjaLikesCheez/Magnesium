import Foundation
import Observation
import RadarrAPI

extension ReleaseBrowser {
	struct Options: Equatable {
		enum Filter { case all, approved, rejected, torrent, usenet }
		enum Order { case priority, newest, smallest, score, seeders }
		var filter = Filter.all
		var order = Order.priority

		func visible(_ reports: [ReleaseResult]) -> [ReleaseResult] {
			let rows = reports.filter { row in
				switch filter {
				case .all: true
				case .approved: row.approved == true && !row.isRejected
				case .rejected: row.isRejected
				case .torrent: row.protocol == "torrent"
				case .usenet: row.protocol == "usenet"
				}
			}
			switch order {
			case .priority: return rows
			case .newest: return rows.sorted { ($0.minutes ?? .infinity) < ($1.minutes ?? .infinity) }
			case .smallest: return rows.sorted { ($0.size ?? .max) < ($1.size ?? .max) }
			case .score: return rows.sorted { ($0.customFormatScore ?? .min) > ($1.customFormatScore ?? .min) }
			case .seeders: return rows.sorted { ($0.knownSeeders ?? -1) > ($1.knownSeeders ?? -1) }
			}
		}
	}

	@MainActor @Observable final class Model {
		let session: RadarrSession
		let generation: UUID
		private(set) var searchEpoch: UUID?
		private(set) var review: ReleaseReview.Model?
		private var scope: ReleaseScope?
		private var request: UUID?
		private(set) var items: [ReleaseResult]?
		private(set) var failed = false
		var loading: Bool { request != nil }
		var isStale: Bool { items != nil && failed }
		var selected: ReleaseResult.ID? {
			didSet { review = selectedItem.map { ReleaseReview.Model(browser: self, row: $0) } }
		}
		var selectedItem: ReleaseResult? { items?.first { $0.id == selected } }
		var problem: ConnectionForm.Model.Problem?
		var options = Options()

		init(session: RadarrSession) {
			self.session = session
			generation = session.generation
		}

		func searchAgain() async {
			guard let scope, !loading else { return }
			selected = nil
			await load(scope)
		}

		func load(_ target: ReleaseScope) async {
			guard !Task.isCancelled, generation == session.generation else { return }
			if scope != target {
				scope = target
				selected = nil
				items = nil
				failed = false
				problem = nil
				options = Options()
			}
			let grabs = session.grabs
			// Don't replace a cache entry while Radarr may still be resolving a submitted key.
			guard !grabs.attempts.values.contains(where: { $0.state == .sending }) else {
				failed = true
				return
			}
			let token = UUID()
			let epoch = grabs.beginSearch()
			defer { grabs.endSearch() }
			request = token
			defer { if request == token { request = nil } }
			do {
				let reports = try await session.withClient { try await $0.releases(target) }
				guard request == token, generation == session.generation, !Task.isCancelled else { return }
				items = reports
				searchEpoch = epoch
				// A refresh can change the decision or match without changing the cache key.
				review = nil
				failed = false
				problem = nil
			} catch {
				guard request == token, generation == session.generation, !Task.isCancelled else { return }
				failed = true
				switch error as? RadarrError {
				case .http(404), .http(405): problem = .unsupported
				default: problem = ConnectionForm.Model.Problem(error)
				}
			}
		}
	}
}

extension ReleaseResult {
	var isRejected: Bool { rejected == true || temporarilyRejected == true || rejections?.isEmpty == false }
	var decision: String {
		if temporarilyRejected == true { return "Temporarily rejected" }
		if isRejected { return "Rejected" }
		return approved == true ? "Approved" : "No decision"
	}

	var knownSeeders: Int? { seeders.flatMap { $0 >= 0 ? $0 : nil } }
	var peerSummary: String? {
		guard self.protocol == "torrent" || seeders != nil || leechers != nil else { return nil }
		let seeds = knownSeeders?.formatted() ?? "Unknown"
		let leeches = leechers.flatMap { $0 >= 0 ? $0.formatted() : nil } ?? "Unknown"
		return "Seeders: \(seeds) · Leechers: \(leeches)"
	}

	var minutes: Double? { ageMinutes ?? ageHours.map { $0 * 60 } ?? age.map { Double($0) * 1440 } }
	var ageLabel: String? {
		guard let minutes else { return nil }
		if minutes >= 1440 { return "\((minutes / 1440).rounded(.down).formatted()) d" }
		if minutes >= 60 { return "\((minutes / 60).rounded(.down).formatted()) h" }
		return "\(max(0, minutes).rounded(.down).formatted()) min"
	}
}
