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
			case load, unsupported, changed, rejected, uncertain
			var title: String { "Custom Formats" }
			var systemName: String { "exclamationmark.triangle" }
			var subtitle: String {
				switch self {
				case .load: "Couldn’t load formats and profiles. Displayed values may be out of date."
				case .unsupported: "This installation doesn’t provide custom format settings."
				case .changed: "Settings may have changed. Reload and review before making changes."
				case .rejected: "Radarr rejected this format. Check the name and conditions before reviewing again."
				case .uncertain: "Some changes aren’t confirmed. Check Radarr. Nothing will be sent again."
				}
			}
		}

		private weak var session: RadarrSession?
		private let generation: UUID
		private var revision: UUID?
		private var pending: FormatChange?
		private var createdID: Int?
		private var reviewedFormats: Set<Int> = []
		private var reviewedProfiles: Set<Int> = []
		private var original: CustomFormat?
		// Unlike the review token, this survives edits within one open draft.
		private(set) var editorID = UUID()
		var draft: CustomFormat? {
			didSet {
				if draft != oldValue { token = UUID() }
				if draft?.id != oldValue?.id {
					editorID = UUID()
					original = snapshot?.rows.first { $0.id == draft?.id }
				}
				if problem == .rejected { problem = nil }
			}
		}
		var conflictingDraft: Bool {
			guard let draft, draft.id != 0 else { return false }
			return original == nil || snapshot?.rows.first { $0.id == draft.id } != original
		}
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
		var editable: Bool { current && !busy && !stale && (problem == nil || problem == .rejected) && snapshot != nil }

		func review(_ change: FormatChange) -> Review? {
			guard editable, snapshot?.allows(change) == true else { return nil }
			if let draft, change != .save(draft) || conflictingDraft { return nil }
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
				if preservingDraft && pending == nil && fresh != snapshot {
					problem = .changed
					return
				}
				if fresh != snapshot || problem != nil { token = UUID() }
				snapshot = fresh
				revision = start
				if let pending {
					let target = creationCandidate(for: pending, in: fresh)
					unconfirmed = pending.remaining(in: fresh, createdID: target, reviewedProfiles: reviewedProfiles)
					if unconfirmed.isEmpty {
						if case .save(let saved) = pending, saved == draft { draft = nil }
						clearPending()
					}
				}
				problem = pending == nil ? nil : .uncertain
			} catch {
				let unsupported = error as? RadarrError == .http(404) || error as? RadarrError == .http(405)
				problem = pending != nil ? .uncertain : (unsupported ? .unsupported : .load)
			}
		}

		// A POST can persist before its response fails. Only consider a unique new ID;
		// remaining still verifies the full format and every reviewed profile.
		private func creationCandidate(for change: FormatChange, in catalog: FormatCatalog) -> Int? {
			guard case .save(let draft) = change, draft.id == 0 else { return nil }
			let candidates = catalog.rows.filter { $0.comparisonName == draft.comparisonName }
			guard candidates.count == 1, let row = candidates.first, !reviewedFormats.contains(row.id),
				createdID == nil || createdID == row.id else { return nil }
			return row.id
		}

		private func clearPending() {
			pending = nil
			createdID = nil
			reviewedFormats = []
			reviewedProfiles = []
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
			} catch RadarrError.validation {
				// A batch may have partially applied even on validation failure.
				if case .save = request.change {
					token = UUID()
					problem = .rejected
					return
				}
			} catch {
				// Reconcile ambiguous transport and response failures without replay.
			}
			token = UUID()
			pending = request.change
			reviewedFormats = Set(snapshot.rows.map(\.id))
			reviewedProfiles = Set(snapshot.profiles.map(\.id))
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
