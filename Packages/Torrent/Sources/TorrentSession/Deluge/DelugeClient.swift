import Common
import Deluge
import Foundation

final class DelugeClient: TorrentClient {
	private let client: Deluge
	private let session: DelugeSession

	init(session: DelugeSession) {
		self.session = session
		self.client = session.client
	}

	func refresh() async throws(TorrentClientError) -> ([StandardTorrent], [StandardLabel]) {
		do {
			let torrentsAndLabels = try await client.request(.updateUIForApp)

			return await MainActor.run {
				let torrents = torrentsAndLabels.torrents.compactMap(StandardTorrent.init)
				let labels = torrentsAndLabels.labels.map(StandardLabel.init)

				return (torrents, labels)
			}
		} catch {
			throw reportDelugeFailure(error, operation: .refresh)
		}
	}

	func refreshFiles(_ torrent: StandardTorrent) async throws(TorrentClientError) -> [StandardTorrentFile] {
		func torrentFiles(in items: [DelugeTorrentItem]) -> [StandardTorrentFile] {
			items.reduce(into: [StandardTorrentFile]()) { result, item in
				switch item {
				case .file(let file):
					result.append(file.standard)
				case .directory(_, let items):
					result.append(contentsOf: torrentFiles(in: items))
				}
			}
		}
		do {
			return torrentFiles(in: try await client.request(.torrentItems(hash: torrent.hash)))
		} catch {
			throw reportDelugeFailure(error, operation: .refreshFiles)
		}
	}

	@concurrent
	private static func readFile(_ url: URL) async -> String? {
		guard url.isFileURL, let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
		return data.base64EncodedString()
	}

	func add(_ source: TorrentSource) async throws(TorrentClientError) {
		do throws(Deluge.Error) {
			switch source {
			case let .magnet(url): try await client.request(.add(magnetURL: url))
			case let .web(url): try await client.request(.add(url: url))
			case let .file(url):
				guard let contents = await Self.readFile(url) else {
					throw .response(.message("Cannot read the selected torrent file."))
				}
				let upload = DelugeRequest<String>(
					method: "core.add_torrent_file",
					args: [url.lastPathComponent, contents, [String: Any]()]
				)
				try await client.request(upload)
			}
		} catch {
			throw reportDelugeFailure(error, operation: .addLink)
		}
	}

	func paths(_ torrent: StandardTorrent) async throws(TorrentClientError) -> [String] {
		func torrentPaths(in items: [DelugeTorrentItem]) -> [String] {
			items.reduce(into: [String]()) { result, item in
				switch item {
				case .file(let file):
					result.append(file.path)
				case .directory(let name, let items):
					result.append(name)
					result.append(contentsOf: torrentPaths(in: items))
				}
			}
		}
		// TODO: Make deluge use a cross import overlay so we don't get fucking combine all the time... : https://sundayswift.com/posts/cross-import-overlays/
		do {
			let items = try await client.request(.torrentItems(hash: torrent.hash))
			return torrentPaths(in: items)
		} catch {
			throw reportDelugeFailure(error, operation: .paths)
		}
	}

	func pause(_ torrents: [StandardTorrent]) async throws(TorrentClientError) {
		do {
			try await client.request(.pause(hashes: torrents.map(\.hash)))
		} catch {
			throw reportDelugeFailure(error, operation: .pause)
		}
	}

	func resume(_ torrents: [StandardTorrent]) async throws(TorrentClientError) {
		do {
			try await client.request(.resume(hashes: torrents.map(\.hash)))
		} catch {
			throw reportDelugeFailure(error, operation: .resume)
		}
	}

	func remove(_ torrents: [StandardTorrent], _ removeData: Bool) async throws(TorrentClientError) {
		let failures: [RemoveTorrentError]
		do {
			failures = try await client.request(.remove(hashes: torrents.map(\.hash), removeData: removeData))
		} catch {
			throw reportDelugeFailure(error, operation: .remove)
		}
		if !failures.isEmpty { throw .removalFailed(failures.map(\.hash)) }
	}

	func verify(_ torrents: [StandardTorrent]) async throws(TorrentClientError) {
		do {
			try await client.request(.recheck(hashes: torrents.map(\.hash)))
		} catch {
			throw reportDelugeFailure(error, operation: .verify)
		}
	}

	func setLabel(_ label: StandardLabel, _ torrents: [StandardTorrent]) async throws(TorrentClientError) {
		for torrent in torrents {
			do throws(Deluge.Error) {
				try await self.client.request(.setLabel(hash: torrent.hash, label: label.name))
			} catch {
				throw reportDelugeFailure(error, operation: .setLabel)
			}
		}
	}

	func updateTrackers(_ torrents: [StandardTorrent]) async throws(TorrentClientError) {
		do {
			try await client.request(.reannounce(hashes: torrents.map(\.hash)))
		} catch {
			throw reportDelugeFailure(error, operation: .updateTrackers)
		}
	}

	func moveDownloadFolder(_ path: String, _ torrents: [StandardTorrent]) async throws(TorrentClientError) {
		do {
			try await client.request(.move(hashes: torrents.map(\.hash), path: path))
		} catch {
			throw reportDelugeFailure(error, operation: .moveDownloadFolder)
		}
	}

	/// Captures structural Deluge failures (decode/encode/auth) before wrapping for the caller.
	private func reportDelugeFailure(
		_ error: Deluge.Error,
		operation: ErrorReporting.Operation
	) -> TorrentClientError {
		switch error {
		case .decoding:
			ErrorReporting.capture(error, feature: .decoding, operation: operation)
		case .encoding:
			ErrorReporting.capture(error, feature: .encoding, operation: operation)
		case .response(.unauthenticated):
			ErrorReporting.capture(error, feature: .login, operation: operation)
		default:
			break
		}
		return .deluge(error)
	}
}
