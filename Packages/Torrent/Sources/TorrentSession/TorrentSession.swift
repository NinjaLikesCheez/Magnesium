import Common
import Deluge
import Foundation
import Observation
import Security
import TorrentPreferences

@Observable
public final class TorrentSession: TorrentSessionProtocol {
	public private(set) var server: TorrentServer?
	private let preferences: TorrentPreferences
	package private(set) var needsRestoration = true

	public private(set) var client: any TorrentClient = NullTorrentClient()

	public enum Error: Swift.Error {
		case missingKeychainData(server: TorrentServer)
		case decodingFailed(String)
		case notImplemented
	}

	public convenience init(_ preferences: TorrentPreferences) {
		self.init(deferredRestoration: preferences)
		try? restoreSelection()
	}

	package init(deferredRestoration preferences: TorrentPreferences) {
		self.preferences = preferences

		let selectedServerID = Observations {
			preferences.selectedServerID
		}

		Task { [weak self] in
			for await id in selectedServerID {
				guard let self else { return }
				// Observations also emits the initial value. Only follow subsequent selection changes.
				guard !needsRestoration, id != server?.id else { continue }
				try? restoreSelection()
			}
		}
	}

	/// Protected data can become available just before the Keychain is ready. Allow a short
	/// grace period, then let the caller offer a retry instead of waiting indefinitely.
	package func restoreIfNeeded(isProtectedDataAvailable: () -> Bool) async throws(TorrentPreferences.Error) {
		var delays = [Duration.milliseconds(250), .milliseconds(750)].makeIterator()
		while needsRestoration, !Task.isCancelled, isProtectedDataAvailable() {
			do {
				try restoreSelection()
				return
			} catch {
				guard case let .keychain(.system(status)) = error,
					status == errSecInteractionNotAllowed || status == errSecNotAvailable,
					let delay = delays.next()
				else { throw error }

				do {
					try await Task.sleep(for: delay)
				} catch {
					return
				}
			}
		}
	}

	private func restoreSelection() throws(TorrentPreferences.Error) {
		// A failed read must leave the saved selection intact for the next unlock or foreground event.
		let selected = try preferences.getSelectedServer()
		try? _setServer(selected)
	}

	public func setServer(_ server: TorrentServer) throws(Error) {
		try _setServer(server)
	}

	public func reset() {
		needsRestoration = false
		server = nil
		client = NullTorrentClient()
		preferences.selectedServerID = nil
	}

	private func _setServer(_ server: TorrentServer?) throws(Error) {
		if let server = server {
			do {
				client = try TorrentSession.client(server: server)
				self.server = server
				needsRestoration = false
				if preferences.selectedServerID != server.id {
					preferences.selectedServerID = server.id
				}
			} catch {
				reset()
				throw error
			}
		} else {
			reset()
		}
	}
}

extension TorrentSession {
	static func client(server: TorrentServer) throws(Error) -> any TorrentClient {
		switch server.type {
		case .deluge:
			let decoder = JSONDecoder()
			guard let keychainData = server.keychainData else {
				let error = Error.missingKeychainData(server: server)
				ErrorReporting.capture(error, feature: .keychain, operation: .missingData)
				throw error
			}

			do {
				let settings = try decoder.decode(DelugeServerSettings.self, from: server.data)
				let keychain = try decoder.decode(DelugeKeychainData.self, from: keychainData)
				let client = Deluge(
					baseURL: settings.url,
					password: keychain.password,
					basicAuthentication: keychain.basicAuthentication
				)

				return DelugeClient(session: .init(client: client))
			} catch let error as DecodingError {
				ErrorReporting.capture(error, feature: .decoding, operation: .serverSettings)
				throw Error.decodingFailed(error.localizedDescription)
			} catch {
				fatalError("Unhandled Error: \(error)")
			}
		case .qbittorrent:
			let error = Error.notImplemented
			ErrorReporting.capture(error, feature: .session, operation: .qbittorrentClient)
			throw error
		}
	}
}

extension TorrentSession.Error: VisualError, Identifiable {
	public var id: Self { self }

	public var title: String {
		switch self {
		case .missingKeychainData:
			"Keychain Data is Missing"
		case .decodingFailed:
			"Decoding Failed"
		case .notImplemented:
			"Not Implemented"
		}
	}

	public var subtitle: String {
		switch self {
		case let .missingKeychainData(server):
			"Keychain data is missing for server: \(server.name)"
		case let .decodingFailed(error):
			"Couldn't decode server settings: \(error)"
		case .notImplemented:
			"This feature is not implemented yet"
		}
	}

	public var systemName: String {
		switch self {
		case .missingKeychainData:
			"lock.trianglebadge.exclamationmark.fill"
		case .decodingFailed:
			"gear.badge.xmark"
		case .notImplemented:
			"questionmark.diamond"
		}
	}
}
