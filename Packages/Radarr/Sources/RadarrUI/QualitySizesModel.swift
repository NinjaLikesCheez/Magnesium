import Common
import Foundation
import Observation
import RadarrAPI

extension QualitySizes {
	struct Draft: Equatable {
		var minimum, preferred, maximum: String

		init(_ row: QualityDefinition) {
			minimum = row.minSize.map { String($0) } ?? ""
			preferred = row.preferredSize.map { String($0) } ?? ""
			maximum = row.maxSize.flatMap { $0 == 0 ? nil : String($0) } ?? ""
		}

		func applying(to row: QualityDefinition) throws -> QualityDefinition {
			func parse(_ text: String) throws -> Double? {
				if text.isEmpty { return nil }
				guard let value = Double(text.replacingOccurrences(of: ",", with: ".")), value.isFinite else {
					throw RadarrError.validation
				}
				return value
			}
			var result = row
			result.minSize = try parse(minimum)
			result.preferredSize = try parse(preferred)
			if maximum != Draft(row).maximum || (row.maxSize == 0 && self != Draft(row)) {
				result.maxSize = try parse(maximum)
				guard result.maxSize != 0 else { throw RadarrError.validation }
			}
			return result
		}
	}

	@MainActor @Observable final class Model {
		enum Problem: VisualError {
			case load, unsupported, changed, uncertain
			var title: String { "Quality Sizes" }
			var systemName: String { "exclamationmark.triangle" }
			var subtitle: String {
				switch self {
				case .load: "Couldn’t load current sizes. Any displayed values may be out of date."
				case .unsupported: "This installation doesn’t provide quality size settings."
				case .changed: "Settings may have changed. Reload and review them before making changes."
				case .uncertain: "Save not confirmed. Check current sizes on Radarr. Nothing will be sent again."
				}
			}
		}

		private weak var session: RadarrSession?
		private let generation: UUID
		private var revision: UUID?
		private var resetToken: UUID?
		private var pending: [QualityDefinition]?
		private(set) var review = UUID()
		private(set) var busy = false
		private(set) var snapshot: QualitySizesSnapshot?
		private(set) var problem: Problem?
		var drafts: [Int: Draft] = [:]
		var waitForCache: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(5)) }

		init(session: RadarrSession) {
			self.session = session
			generation = session.generation
		}

		var job: CommandJob? { current ? session?.commands.jobs[.resetQualityDefinitions] : nil }
		private var current: Bool { session?.generation == generation }
		var stale: Bool { snapshot != nil && revision != session?.qualityRevision }
		var editable: Bool { current && !busy && !stale && problem == nil && job == nil }
		var dirty: Bool { snapshot?.rows.contains { drafts[$0.id] != Draft($0) } == true }
		var canReset: Bool { editable && !dirty && snapshot?.rows.isEmpty == false }
		var canSave: Bool { editable && dirty && edited != nil && edited != snapshot?.rows }
		private var edited: [QualityDefinition]? {
			guard let snapshot else { return nil }
			return try? snapshot.rows.map { row in
				guard let draft = drafts[row.id] else { throw RadarrError.validation }
				let result = try draft.applying(to: row)
				guard result == row || snapshot.limits.allows(result) else { throw RadarrError.validation }
				return result
			}
		}

		func refreshVisible() async {
			guard dirty else { return await refresh() }
			guard current, stale, !busy, pending == nil, job == nil, let session, let snapshot else { return }
			busy = true
			defer { busy = false }
			let start = session.qualityRevision
			guard await preflight(session, snapshot, revision: start) else { return }
			revision = start
			problem = nil
		}

		func refresh() async {
			guard current, !busy, let session else { return }
			busy = true
			defer { busy = false }
			await read(session)
		}

		private func read(_ session: RadarrSession) async {
			let start = session.qualityRevision
			do {
				if pending != nil { try await waitForCache() }
				guard current else { return }
				let fresh = try await session.withClient { try await $0.qualitySizes() }
				guard current, start == session.qualityRevision else { throw CancellationError() }
				snapshot = fresh
				revision = start
				review = UUID()
				drafts = Dictionary(uniqueKeysWithValues: fresh.rows.map { ($0.id, Draft($0)) })
				if pending == fresh.rows { pending = nil }
				problem = pending == nil ? nil : .uncertain
			} catch {
				let unsupported = error as? RadarrError == .http(404) || error as? RadarrError == .http(405)
				problem = pending != nil ? .uncertain : (unsupported ? .unsupported : .load)
			}
		}

		func acknowledge() {
			guard !busy, pending != nil else { return }
			pending = nil
			problem = .changed
		}

		private func preflight(_ session: RadarrSession, _ original: QualitySizesSnapshot, revision: UUID?) async -> Bool {
			// UpdateMany does not clear Radarr's five-second definition cache.
			do {
				try await waitForCache()
				guard current, revision == session.qualityRevision else { throw CancellationError() }
				let fresh = try await session.withClient { try await $0.qualitySizes() }
				guard current, revision == session.qualityRevision, fresh == original else { throw CancellationError() }
				return true
			} catch {
				problem = .changed
				return false
			}
		}

		func save() async {
			guard canSave, let session, let snapshot, let edited else { return }
			busy = true
			defer { busy = false }
			guard await preflight(session, snapshot, revision: revision) else { return }
			do {
				try await session.withMutation(isCurrent: {
					self.current && !self.stale && self.job == nil && self.edited == edited
				}, { try await $0.updateSizes(edited, from: snapshot) })
			} catch is CancellationError {
				problem = .changed
				return
			} catch {
				// Even a failed batch may have applied some changes. Only GETs follow dispatch.
			}
			pending = edited
			problem = .uncertain
			if current { await read(session) }
		}

		func authorizesReset(_ token: UUID?) -> Bool {
			token != nil && token == resetToken && current && !stale && !dirty
		}

		func reset(review token: UUID) async {
			guard token == review, canReset, let session, let snapshot else { return }
			busy = true
			defer { busy = false; resetToken = nil }
			guard await preflight(session, snapshot, revision: revision) else { return }
			resetToken = token
			review = UUID()
			await session.commands.submit(.resetQualityDefinitions, qualityReview: token)
			revision = nil
			if job == nil { problem = .changed }
			if job?.canDismiss == true { await read(session) }
		}
	}
}
