import Common
import Foundation
import Observation
import RadarrAPI

extension RootFolders {
	/// A path is opaque, including Unicode normalization. Never resolve a saved ID on another connection.
	struct Choice: Hashable {
		fileprivate let scope: UUID
		fileprivate let id: Int
		fileprivate let path: Data
	}

	@Observable @MainActor final class Model {
		private weak var session: RadarrSession?
		private let scope = UUID()
		private(set) var items: [RootFolder]?
		private(set) var busy = false
		private(set) var stale = false
		var problem: Problem?
		private var pending: (change: Change, accepted: Bool)?
		var unresolved: Bool { pending != nil }
		var ready: Bool { items != nil && !busy && !stale && !unresolved && session != nil }

		init(session: RadarrSession) { self.session = session }

		func invalidate() {
			session = nil
			items = nil
			pending = nil
			problem = nil
		}

		func choice(for root: RootFolder) -> Choice? {
			let choice = Choice(scope: scope, id: root.id, path: Data(root.path.utf8))
			return resolve(choice) == nil ? nil : choice
		}

		func resolve(_ choice: Choice) -> RootFolder? {
			guard ready, choice.scope == scope else { return nil }
			return items?.first { $0.accessible && $0.id == choice.id && $0.path.utf8.elementsEqual(choice.path) }
		}

		/// Re-read immediately before submitting a movie. Never silently substitute the first available root.
		func validate(_ choice: Choice) async -> RootFolder? {
			guard choice.scope == scope, !busy else { return nil }
			await refresh()
			return Task.isCancelled ? nil : resolve(choice)
		}

		func folders(at path: String) async throws -> DirectoryListing {
			guard let session else { throw CancellationError() }
			return try await session.withClient { try await $0.folders(at: path) }
		}

		func refresh() async {
			guard !busy, session != nil else { return }
			busy = true
			defer { busy = false }
			await readBack()
		}

		private enum Change: Sendable {
			case add(String, id: Int? = nil), remove(Int)

			func confirmed(by roots: [RootFolder]) -> Bool {
				switch self {
				case .add(let path, let id):
					roots.contains { (id == nil || $0.id == id) && $0.path.utf8.elementsEqual(path.utf8) }
				case .remove(let id): !roots.contains { $0.id == id }
				}
			}
		}

		private func readBack() async {
			guard let session else { return }
			do {
				let roots = try await session.withClient { try await $0.rootFolders() }
				guard self.session != nil else { return }
				items = roots
				if let change = pending?.change, change.confirmed(by: roots) {
					// A later import inventory can still list a root we just removed.
					switch change {
					case .remove(let id): session.edits.removedRootIDs.insert(id)
					case .add(_, let id):
						if let id { session.edits.removedRootIDs.remove(id) }
					}
					pending = nil
					session.edits.releaseRootChange(scope)
				}
				// A list contradicting an accepted write isn't fresh enough to acknowledge or pick from.
				stale = pending?.accepted == true
				problem = unresolved ? .uncertain : nil
			} catch {
				guard self.session != nil else { return }
				stale = true
				if unresolved { problem = .uncertain } else if !Task.isCancelled { problem = Problem(error) }
			}
		}

		// A missing acknowledgement isn't proof of failure. Require review of a fresh list before another change.
		func acknowledge() {
			guard !busy, !stale, items != nil else { return }
			session?.edits.releaseRootChange(scope)
			pending = nil
			problem = nil
		}

		func add(_ path: String) async {
			guard ready else { return }
			guard path.contains(where: { !$0.isWhitespace }), !path.utf8.contains(0),
				items?.contains(where: { $0.path.utf8.elementsEqual(path.utf8) }) == false
			else {
				problem = .invalid
				return
			}
			await change(.add(path))
		}

		func remove(_ root: RootFolder) async {
			guard ready, items?.contains(where: { $0.id == root.id && $0.path.utf8.elementsEqual(root.path.utf8) }) == true
			else { return }
			await change(.remove(root.id))
		}

		private func reserve(_ change: Change, in edits: MovieEdits) -> Bool {
			if case .add(let path, _) = change {
				let tree = ImportSourceReservation(downloadID: nil, paths: [path])
				guard !edits.overlapsPhysicalMove(tree), edits.removal?.overlapsDeletion(tree) != true else {
					problem = .invalid
					return false
				}
				edits.creatingRoots[scope] = tree
			} else if case .remove(let id) = change {
				guard let root = items?.first(where: { $0.id == id }) else { return false }
				let use = MovieEdits.RootUse(id: id, tree: .init(downloadID: nil, paths: [root.path]))
				guard edits.allowsRootRemoval(use) else {
					problem = .inUse
					return false
				}
				edits.removingRoots[scope] = use
			}
			return true
		}

		private func change(_ change: Change) async {
			guard ready, let session else { return }
			let edits = session.edits
			guard reserve(change, in: edits) else { return }
			busy = true
			problem = nil
			defer {
				if pending == nil { edits.releaseRootChange(scope) }
				busy = false
			}
			do {
				let accepted: Change = try await session.withMutation(isCurrent: { [scope] in
					guard case .remove = change else { return true }
					guard let root = edits.removingRoots[scope] else { return false }
					return edits.allowsRootRemoval(root)
				}, { client in
					switch change {
					case .add(let path, _):
						try await client.checkFolder(path: path)
						let added = try await client.addRootFolder(path: path)
						return .add(added.path, id: added.id)
					case .remove(let id):
						try await client.removeRootFolder(id: id)
						return change
					}
				})
				guard self.session != nil else { return }
				pending = (accepted, true)
			} catch RadarrWriteError.uncertain {
				guard self.session != nil else { return }
				pending = (change, false)
			} catch {
				guard self.session != nil, !(error is CancellationError) else { return }
				let rejected = error as? RadarrError
				if case .remove = change {
					await readBack()
					guard self.session != nil else { return }
					problem = rejected == .validation || rejected == .http(409) ? .inUse : Problem(error)
				} else {
					problem = rejected == .validation || rejected == .http(409) ? .invalid : Problem(error)
				}
				return
			}
			await readBack()
		}
	}
}

extension RootFolders.Model {
	enum Problem: VisualError, Identifiable {
		case unavailable, unsupported, invalid, inUse, uncertain, browse
		var id: Self { self }
		var systemName: String { "folder.badge.questionmark" }
		var title: String {
			switch self {
			case .unavailable: "Root folders unavailable"
			case .unsupported: "Operation unavailable"
			case .invalid: "Check the folder"
			case .inUse: "Folder may be in use"
			case .uncertain: "Change not confirmed"
			case .browse: "Can’t browse this path"
			}
		}
		var subtitle: String {
			switch self {
			case .unavailable: "Check the Radarr connection and refresh."
			case .unsupported: "Check the server version and access to this feature."
			case .invalid: "Choose a different folder that exists and Radarr can write to."
			case .inUse: "Check for imports, movies or lists using this folder."
			case .uncertain: "Refresh and review the folders before making another change. Nothing was retried."
			case .browse: "Check the server path and Radarr’s access, then browse again."
			}
		}
		init(_ error: any Error) {
			switch error as? RadarrError {
			case .http(404), .http(405): self = .unsupported
			default: self = .unavailable
			}
		}
	}
}
