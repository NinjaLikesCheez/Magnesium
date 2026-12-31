import Common
import Foundation
import Observation
import RadarrAPI

extension MediaPolicies {
	@Observable @MainActor final class Model {
		enum Problem: VisualError {
			case load, unsupported, example, changed, rejected, uncertain
			var title: String { "Radarr Settings" }
			var systemName: String { "exclamationmark.triangle" }
			var subtitle: String {
				switch self {
				case .load: "Couldn’t load current settings. Displayed values may be out of date."
				case .unsupported: "This installation doesn’t provide these settings."
				case .example: "Radarr couldn’t provide both examples. Check your formats and try again."
				case .changed: "Settings or examples may have changed. Reload and review before saving."
				case .rejected: "Radarr rejected these settings. Check your edits and server permissions."
				case .uncertain: "Save not confirmed. Check current settings on Radarr. Nothing will be sent again."
				}
			}
		}

		let session: RadarrSession
		let kind: MediaPolicy.Kind
		private let generation: UUID
		private var edits: [MediaPolicy.Field: String] = [:]
		private var sampling: UUID?
		private var pending: MediaPolicy?
		private(set) var snapshot: MediaPolicy?
		private(set) var example: NamingPolicyExample?
		private(set) var problem: Problem?
		private(set) var busy = false
		private(set) var saved = false
		private(set) var review = UUID()
		private(set) var editor = UUID()

		init(session: RadarrSession, kind: MediaPolicy.Kind) {
			self.session = session
			self.kind = kind
			generation = session.generation
		}

		var current: Bool { generation == session.generation }
		var dirty: Bool { !edits.isEmpty }
		var previewing: Bool { sampling != nil }
		var editable: Bool {
			current && !busy && snapshot != nil && pending == nil
				&& (problem == nil || problem == .example || problem == .rejected)
		}
		private var draft: MediaPolicy? { try? snapshot?.applying(edits) }
		var canSave: Bool {
			session.adminWrite == nil && editable && dirty && (kind != .naming || example != nil)
				&& draft != nil && draft != snapshot
		}
		var invalid: String? {
			do { _ = try snapshot?.applying(edits); return nil } catch {
				switch error as? MediaPolicy.Invalid {
				case .permission: return "Use an octal folder mode from 700 to 777 with full owner access."
				case .path: return "Use an absolute server path below the volume root, without . or .. segments."
				case .space: return "Reserve at least 100 MB, in whole megabytes."
				case .days: return "Enter zero or a positive whole number of days."
				case .extensions: return "Enter the extra file extensions to import."
				case .format: return "Check tokens. Use a movie title in both formats and a year in the file format, "
					+ "or use Original Title or Original Filename for the file."
				default: return "Check the values in your draft."
				}
			}
		}

		func languages(for field: MediaPolicy.Field) -> [MediaPolicy.Language] {
			snapshot?.languages(for: field) ?? []
		}

		func value(_ field: MediaPolicy.Field) -> String { edits[field] ?? snapshot?.value(field) ?? "" }

		func edit(_ field: MediaPolicy.Field, _ text: String) {
			guard editable, let snapshot, !value(field).utf8.elementsEqual(text.utf8) else { return }
			edits[field] = snapshot.value(field).utf8.elementsEqual(text.utf8) ? nil : text
			review = UUID()
			sampling = nil
			example = nil
			problem = nil
			saved = false
		}

		var risks: [String] {
			guard kind == .management else { return [] }
			var warnings: [String] = []
			if edits[.recycleBin] == "" { warnings.append("Deleted files will no longer go to the recycle folder.") }
			if edits[.skipFreeSpaceCheckWhenImporting] == "true" { warnings.append("Imports can fill the disk.") }
			if value(.useScriptImport) == "true", edits[.useScriptImport] != nil || edits[.scriptImportPath] != nil {
				warnings.append("Radarr can execute the selected script during imports.")
			}
			if value(.setPermissionsLinux) == "true", value(.chmodFolder).hasSuffix("777") {
				warnings.append("Everyone will have write access to new folders.")
			}
			return warnings
		}

		func preview() async {
			guard editable, kind == .naming, let draft else { return }
			let token = UUID()
			review = UUID()
			sampling = token
			example = nil
			problem = nil
			defer { if sampling == token { sampling = nil } }
			do {
				let response = try await session.withClient { try await $0.namingExample(draft) }
				guard current, sampling == token else { return }
				example = response
			} catch {
				guard current, sampling == token, !Task.isCancelled else { return }
				problem = .example
			}
		}

		private func install(_ fresh: MediaPolicy) {
			snapshot = fresh
			edits.removeAll()
			example = nil
			editor = UUID()
			review = UUID()
			problem = nil
		}

		func reload() async {
			guard current, !busy else { return }
			busy = true
			defer { busy = false }
			sampling = nil
			review = UUID()
			saved = false
			await read()
		}

		private func read() async {
			guard current else { return }
			do {
				let fresh = try await session.withClient { [kind] in try await $0.mediaPolicy(kind) }
				guard current else { return }
				if let pending {
					guard fresh == pending else { problem = .uncertain; return }
					self.pending = nil
					saved = true
				}
				install(fresh)
			} catch {
				guard current else { return }
				let missing = error as? RadarrError == .http(404) || error as? RadarrError == .http(405)
				problem = pending != nil ? .uncertain : (missing ? .unsupported : .load)
			}
		}

		func dismissStatus() {
			guard pending != nil, !busy else { return }
			pending = nil
			problem = .changed
		}

		func save(review token: UUID) async {
			guard token == review, canSave, let snapshot, let draft else { return }
			busy = true
			session.adminWrite = token
			defer {
				if session.adminWrite == token { session.adminWrite = nil }
				busy = false
				review = UUID()
			}
			do {
				let fresh = try await session.withClient { [kind] in try await $0.mediaPolicy(kind) }
				guard current, fresh == snapshot else { throw CancellationError() }
				if kind == .naming {
					let newExample = try await session.withClient { try await $0.namingExample(draft) }
					guard current, newExample == example else { throw CancellationError() }
				}
			} catch { problem = .changed; return }
			do {
				try await session.withMutation(isCurrent: {
					self.current && self.session.adminWrite == token && self.review == token && self.draft == draft
				}, { try await $0.saveMediaPolicy(draft) })
			} catch is CancellationError {
				problem = .changed
				return
			} catch is RadarrError {
				problem = .rejected
				return
			} catch {
				// After handoff even a lost reply may mean success. Only GET can confirm the result.
			}
			pending = draft
			problem = .uncertain
			await read()
		}
	}
}
