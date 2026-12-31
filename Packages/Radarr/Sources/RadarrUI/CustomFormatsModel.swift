import Common
import Foundation
import Observation
import RadarrAPI

extension CustomFormats {
	struct Review: Equatable, Identifiable {
		let id: UUID
		let change: FormatChange
	}

	@MainActor @Observable final class Model {
		enum Problem: VisualError {
			case load, unsupported, changed, uncertain
			var title: String { "Custom Formats" }
			var systemName: String { "exclamationmark.triangle" }
			var subtitle: String {
				switch self {
				case .load: "Couldn’t load formats and profiles. Displayed values may be out of date."
				case .unsupported: "This installation doesn’t provide custom format settings."
				case .changed: "Settings may have changed. Reload and review before making changes."
				case .uncertain: "Some changes aren’t confirmed. Check Radarr. Nothing will be sent again."
				}
			}
		}

		private weak var session: RadarrSession?
		private let generation: UUID
		private var revision: UUID?
		private var pending: FormatChange?
		private var createdID: Int?
		private(set) var token = UUID()
		private(set) var busy = false
		private(set) var snapshot: FormatCatalog?
		private(set) var problem: Problem?
		private(set) var unconfirmed: Set<Int> = []
		private(set) var pendingRows: [CustomFormat] = []

		init(session: RadarrSession) {
			self.session = session
			generation = session.generation
		}

		private var current: Bool { session?.generation == generation }
		var stale: Bool { snapshot != nil && revision != session?.formatRevision }
		var editable: Bool { current && !busy && !stale && problem == nil && snapshot != nil }

		func review(_ change: FormatChange) -> Review? {
			guard editable, snapshot?.allows(change) == true else { return nil }
			return Review(id: token, change: change)
		}

		func refresh(preservingDraft: Bool = false) async {
			guard current, !busy, let session else { return }
			busy = true
			defer { busy = false }
			await read(session, preservingDraft: preservingDraft)
		}

		private func read(_ session: RadarrSession, preservingDraft: Bool = false) async {
			let start = session.formatRevision
			do {
				let fresh = try await session.withClient { try await $0.formatCatalog() }
				guard current, start == session.formatRevision else { throw CancellationError() }
				if preservingDraft && fresh != snapshot {
					problem = .changed
					return
				}
				if fresh != snapshot || problem != nil { token = UUID() }
				snapshot = fresh
				revision = start
				if let pending {
					unconfirmed = pending.remaining(in: fresh, createdID: createdID)
					if unconfirmed.isEmpty { clearPending() }
				}
				problem = pending == nil ? nil : .uncertain
			} catch {
				let unsupported = error as? RadarrError == .http(404) || error as? RadarrError == .http(405)
				problem = pending != nil ? .uncertain : (unsupported ? .unsupported : .load)
			}
		}

		private func clearPending() {
			pending = nil
			createdID = nil
			pendingRows = []
			unconfirmed = []
		}

		func dismissStatus() {
			guard !busy, pending != nil else { return }
			clearPending()
			problem = .changed
		}

		func submit(_ request: Review) async {
			guard review(request.change) == request, let session, let snapshot else { return }
			busy = true
			defer { busy = false }
			do {
				let fresh = try await session.withClient { try await $0.formatCatalog() }
				guard current, !stale, fresh == snapshot else { throw CancellationError() }
			} catch {
				problem = .changed
				return
			}
			do {
				createdID = try await session.withMutation(isCurrent: {
					self.current && !self.stale && self.token == request.id
				}, { try await $0.applyFormat(request.change, from: snapshot) })
			} catch is CancellationError {
				problem = .changed
				return
			} catch {
				// Even a conflict can follow a partial deletion. Never resubmit the batch.
			}
			token = UUID()
			pending = request.change
			unconfirmed = request.change.ids
			if case .save(let draft) = request.change {
				pendingRows = [draft]
			} else {
				pendingRows = snapshot.rows.filter { request.change.ids.contains($0.id) }
			}
			problem = .uncertain
			if current { await read(session) }
		}
	}
}
