import Common
import Foundation
import Observation
import RadarrAPI

extension ReleasePolicies {
	struct Review: Equatable, Sendable {
		let token: UUID
		let change: ReleasePolicyChange
	}

	@MainActor @Observable final class Model {
		enum Problem: VisualError {
			case load, unsupported, changed, rejected, inUse, uncertain
			var title: String { "Release Policies" }
			var systemName: String { "exclamationmark.triangle" }
			var subtitle: String {
				switch self {
				case .load: "Couldn’t load policies. Displayed values may be out of date."
				case .unsupported: "This installation doesn’t provide these settings."
				case .changed: "Settings changed or couldn’t be verified. Reload and review before saving."
				case .rejected: "Radarr rejected this change. Check the draft and its scope."
				case .inUse: "Couldn’t remove this profile. Check movies, collections and import lists that may use it."
				case .uncertain: "Change not confirmed. Check the server state. Nothing will be sent again."
				}
			}
		}

		private let session: RadarrSession
		private let generation: UUID
		private var token = UUID()
		private var revision: UUID?
		private var pending: (change: ReleasePolicyChange, before: ReleasePolicyCatalog, savedID: Int?)?
		private(set) var busy = false
		private(set) var problem: Problem?
		private(set) var kind = ReleasePolicyKind.quality
		private(set) var catalog: ReleasePolicyCatalog?
		private(set) var editID = UUID()
		private(set) var structure = UUID()
		var draft: ReleasePolicy? {
			get { value }
			set {
				editID = UUID()
				value = newValue
			}
		}
		private var value: ReleasePolicy? {
			didSet {
				token = UUID()
				if problem == .rejected || problem == .inUse { problem = nil }
			}
		}

		var fields: ReleasePolicyFields? {
			draft.map { ReleasePolicyFields(model: self, editID: editID, structure: structure, draft: $0) }
		}

		// Review tokens change on every keystroke. Field identities must survive ordinary typing.
		func update(_ fields: ReleasePolicyFields, structural: Bool, _ change: (inout ReleasePolicy) -> Void) {
			guard editable, fields.editID == editID, fields.structure == structure, var draft else { return }
			change(&draft)
			if structural { structure = UUID() }
			value = draft
		}

		init(session: RadarrSession) {
			self.session = session
			generation = session.generation
		}

		private var current: Bool { session.generation == generation }
		private var latest: UUID { kind == .quality ? session.formatRevision : session.tagRevision }
		var stale: Bool { !current || (catalog != nil && revision != latest) }
		var editable: Bool {
			!busy && !stale && pending == nil && (problem == nil || problem == .rejected || problem == .inUse)
		}

		func load(_ section: ReleasePolicyKind) async {
			guard !busy, current, section == kind || (draft == nil && pending == nil) else { return }
			busy = true
			defer { busy = false }
			if section != kind { catalog = nil; kind = section }
			await read()
		}

		private func read() async {
			let start = latest
			token = UUID()
			do {
				let fresh = try await session.withClient { [kind] in try await $0.releasePolicies(kind) }
				guard current, latest == start else { throw CancellationError() }
				if draft != nil && pending == nil && fresh != catalog {
					problem = .changed
					return
				}
				catalog = fresh
				revision = start
				problem = nil
				if let pending {
					if fresh.confirms(pending.change, from: pending.before, savedID: pending.savedID) {
						self.pending = nil
						draft = nil
					} else {
						problem = .uncertain
					}
				}
			} catch {
				let unsupported = error as? RadarrError == .http(404) || error as? RadarrError == .http(405)
				problem = pending == nil ? (unsupported ? .unsupported : .load) : .uncertain
			}
		}

		func discard() async {
			guard !busy else { return }
			pending = nil
			draft = nil
			await load(kind)
		}

		func revokeReview() { token = UUID() }

		func review(_ change: ReleasePolicyChange) -> Review? {
			guard editable, session.adminWrite == nil, catalog?.allows(change) == true else { return nil }
			switch change {
			case .save(let value): guard draft == value else { return nil }
			case .delete(let id): guard draft == nil || draft?.id == id else { return nil }
			case .raise: guard draft == nil else { return nil }
			}
			return Review(token: token, change: change)
		}

		func submit(_ request: Review) async {
			guard review(request.change) == request, let catalog else { return }
			let write = UUID()
			session.adminWrite = write
			busy = true
			defer {
				if session.adminWrite == write { session.adminWrite = nil }
				busy = false
			}
			do {
				if case .delete(let id) = request.change, kind == .quality {
					let used = try await session.withClient { try await $0.qualityPolicyInUse(id) }
					if used {
						token = UUID()
						problem = .inUse
						return
					}
				}
				let fresh = try await session.withClient { [kind] in try await $0.releasePolicies(kind) }
				guard !stale, fresh == catalog, token == request.token, session.adminWrite == write else {
					throw CancellationError()
				}
			} catch {
				problem = .changed
				return
			}
			token = UUID()
			let authorization = token
			var savedID: Int?
			do {
				savedID = try await session.withMutation(isCurrent: {
					!self.stale && self.token == authorization && self.session.adminWrite == write
				}, { try await $0.applyPolicy(request.change, from: catalog) })
			} catch is CancellationError {
				problem = .changed
				return
			} catch RadarrError.validation, RadarrError.http(409) {
				if case .delete = request.change, kind == .quality { problem = .inUse } else { problem = .rejected }
				return
			} catch {
				// A failed reply does not prove that the profile was left unchanged.
			}
			guard current, session.adminWrite == write else { return }
			pending = (request.change, catalog, savedID)
			if kind == .quality {
				session.recordActivity(.formatPolicy)
				session.recordActivity(.movie)
				session.recordActivity(.collection)
			} else {
				session.recordActivity(.tag)
			}
			await read()
		}
	}
}
