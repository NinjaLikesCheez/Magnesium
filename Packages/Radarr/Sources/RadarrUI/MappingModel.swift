import Foundation
import Observation
import RadarrAPI

@MainActor @Observable final class MappingModel {
	private weak var session: RadarrSession?
	private(set) var rows: [RemoteMapping]?
	private(set) var hosts: [String]?
	private(set) var busy = false
	private(set) var stale = true
	private(set) var unresolved = false
	private(set) var message: String?
	var ready: Bool { !busy && !stale && !unresolved && session?.adminWrite == nil }

	init(session: RadarrSession) { self.session = session }

	func refresh() async {
		guard let session, session.mappings === self, !busy else { return }
		busy = true
		defer { busy = false }
		message = nil
		stale = true
		do {
			rows = try await session.withClient { try await $0.remoteMappings() }
			guard session.mappings === self else { return }
			hosts = try? await session.withClient { client in
				let clients = try await client.providers(.downloadclient)
				return clients.compactMap { provider in
					guard let field = provider.fields.first(where: { $0["name"] == .text("host") }),
						field["type"].string.lowercased() == "textbox",
						[.null, .integer(0), .text("normal")].contains(field["privacy"]) else { return nil as String? }
					let host = field["value"].string
					return RemoteMapping.validHost(host) ? host : nil
				}
			}
			stale = false
		} catch { message = "Couldn’t load path mappings. Refresh before making changes." }
	}

	func acknowledge() {
		if !stale && !busy { unresolved = false; message = nil }
	}

	func change(_ row: RemoteMapping, original: RemoteMapping?, removing: Bool) async -> Bool {
		guard let session, session.mappings === self, ready, let before = rows,
			row.id == (original?.id ?? 0), original.map({ before.contains($0) }) ?? true,
			removing ? row == original : row.valid && !row.conflicts(with: before) && original != row
		else { return false }
		let token = UUID()
		session.adminWrite = token
		busy = true
		message = nil
		defer {
			busy = false
			if session.adminWrite == token { session.adminWrite = nil }
		}
		do {
			let current = try await session.withClient { try await $0.remoteMappings() }
			guard current == before, session.adminWrite == token else {
				stale = true
				message = "Mappings changed. Close this editor and refresh to review them."
				return false
			}
			try await session.withMutation(isCurrent: { session.adminWrite == token }, { client in
				if removing { try await client.removeMapping(row.id) } else { _ = try await client.saveMapping(row) }
			})
		} catch is RadarrWriteError {
			// A response may be lost after persistence. Read back once, never replay the mutation.
		} catch {
			message = "Couldn’t apply the mapping. Check the host and both paths."
			return false
		}
		guard session.adminWrite == token else { return false }
		unresolved = true
		if let after = try? await session.withClient({ try await $0.remoteMappings() }) {
			rows = after
			if removing {
				unresolved = after.contains { $0.id == row.id }
			} else if row.id == 0 {
				let prior = Set(before.map(\.id))
				unresolved = after.filter { !prior.contains($0.id) && row.samePaths(as: $0) }.count != 1
			} else {
				unresolved = !after.contains(row)
			}
		} else { stale = true }
		if unresolved { message = "Change not confirmed. Review the server list before making further changes." }
		return !unresolved
	}
}
