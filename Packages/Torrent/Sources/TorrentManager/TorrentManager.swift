//
//  TorrentManager.swift
//  Magnesium
//
//  Created by ninji on 11/06/2025.
//
import Common
import Observation
import SwiftUI

@MainActor
@Observable
public final class TorrentManager {
	public typealias Hash = String

	private(set) public var torrents: [Hash: StandardTorrent] = [:]
	private(set) public var labels: [StandardLabel] = []

	public var searchQuery: String = ""

	@ObservationIgnored
	private let session: TorrentSessionProtocol

	@ObservationIgnored
	private let preferences: TorrentPreferences

	// One manager owns exactly one connection, including edits to the same server ID.
	private let client: any TorrentClient
	public let serverName: String
	private let activationID: UUID
	@ObservationIgnored private var request = 0
	public private(set) var lastSuccess: Date?
	public private(set) var refreshError: TorrentClientError?
	public private(set) var isRefreshing = false

	public init(session: TorrentSessionProtocol, preferences: TorrentPreferences) {
		self.session = session
		self.preferences = preferences
		client = session.client
		serverName = session.server?.name ?? "Torrents"
		activationID = session.activationID
	}

	private var isCurrent: Bool {
		session.server != nil && activationID == session.activationID && session.client === client
	}

	private func validate(_ targets: [StandardTorrent]) throws(TorrentClientError) {
		guard isCurrent, !targets.isEmpty, targets.allSatisfy({ torrents[$0.hash] === $0 }) else {
			throw .staleSelection
		}
	}

	public func resume(_ torrents: [StandardTorrent]) async throws(TorrentClientError) {
		try validate(torrents)
		try await client.resume(torrents)
		await reconcile()
	}

	public func pause(_ torrents: [StandardTorrent]) async throws(TorrentClientError) {
		try validate(torrents)
		try await client.pause(torrents)
		await reconcile()
	}

	public func delete(_ torrents: [StandardTorrent], removeData: Bool) async throws(TorrentClientError) {
		try validate(torrents)
		do {
			try await client.remove(torrents, removeData)
		} catch {
			if case let .removalFailed(ids) = error {
				let failed = Set(ids)
				discardRemoved(torrents.filter { !failed.contains($0.hash) })
				await reconcile()
			}
			throw error
		}
		discardRemoved(torrents)
		await reconcile()
	}

	/// A successful delete invalidates the detail immediately, even when the follow-up read fails.
	private func discardRemoved(_ rows: [StandardTorrent]) {
		guard isCurrent else { return }
		for row in rows where torrents[row.hash] === row {
			torrents.removeValue(forKey: row.hash)
		}
	}

	public func addLink(_ link: String) async throws(TorrentClientError) {
		guard isCurrent else { throw .staleSelection }
		guard let source = TorrentSource(link: link) else { throw .invalidLinkAdded }
		try await client.add(source)
		await reconcile()
	}

	public func verify(_ torrents: [StandardTorrent]) async throws(TorrentClientError) {
		try validate(torrents)
		try await client.verify(torrents)
		await reconcile()
	}

	public func updateTrackers(_ torrents: [StandardTorrent]) async throws(TorrentClientError) {
		try validate(torrents)
		try await client.updateTrackers(torrents)
		await reconcile()
	}

	/// Refresh failure is displayed as stale data. Never report a committed command as failed.
	private func reconcile() async {
		do { try await refresh() } catch { ErrorReporting.capture(error, feature: .client, operation: .refresh) }
	}

	public func importFiles(_ urls: [URL]) async -> [String] {
		var failures: [String] = []
		for url in urls {
			guard isCurrent, !Task.isCancelled else { break }
			guard url.startAccessingSecurityScopedResource() else {
				failures.append(url.lastPathComponent)
				continue
			}
			defer { url.stopAccessingSecurityScopedResource() }
			do { try await client.add(.file(url)) } catch { failures.append(url.lastPathComponent) }
		}
		if failures.count < urls.count { await reconcile() }
		return failures
	}

	public func paths(for torrent: StandardTorrent) async throws(TorrentClientError) -> [String] {
		try validate([torrent])
		let result = try await client.paths(torrent)
		try validate([torrent])
		return result
	}

	public func refreshFiles(for torrent: StandardTorrent) async throws(TorrentClientError) -> [StandardTorrentFile] {
		try validate([torrent])
		let result = try await client.refreshFiles(torrent)
		try validate([torrent])
		return result
	}

	public func refresh() async throws(TorrentClientError) {
		guard isCurrent, !Task.isCancelled else { return }
		request += 1
		let ticket = request
		isRefreshing = true
		defer { if ticket == request { isRefreshing = false } }

		do {
			let (rows, labels) = try await client.refresh()
			guard isCurrent, ticket == request, !Task.isCancelled else { return }

			// Preserve the observable instance for each hash, independent of dictionary order.
			var next: [Hash: StandardTorrent] = [:]
			next.reserveCapacity(rows.count)
			for row in rows {
				if let existing = torrents[row.hash] {
					existing.update(row)
					next[row.hash] = existing
				} else {
					next[row.hash] = row
				}
			}
			torrents = next
			self.labels = labels.sorted { $0.name < $1.name }
			lastSuccess = Date()
			refreshError = nil
		} catch {
			guard isCurrent, ticket == request, !Task.isCancelled else { return }
			refreshError = error
			throw error
		}
	}

	/// Owned by the scene's task. Changing the interval or leaving the scene cancels the loop.
	public func poll(
		interval: TimeInterval,
		sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
	) async {
		while isCurrent && !Task.isCancelled {
			do {
				try await refresh()
			} catch {
				ErrorReporting.capture(error, feature: .client, operation: .autoRefresh)
			}
			guard interval.isFinite, interval > 0, isCurrent, !Task.isCancelled else { return }
			do { try await sleep(.seconds(interval)) } catch { return }
		}
	}
}

extension TorrentManager {
	public var filteredTorrents: [StandardTorrent] {
		TorrentMapper.map(
			torrents.map(\.value),
			query: searchQuery,
			sortOption: preferences.sortOption,
			filterOptions: preferences.filterOptions
		)
	}

	public var totalUploadSpeed: String {
		torrents
			.values
			.reduce(into: 0) { $0 += $1.uploadRate }
			.formatted(Formatters.bytes)
	}

	public var totalDownloadSpeed: String {
		torrents
			.values
			.reduce(into: 0) { $0 += $1.downloadRate }
			.formatted(Formatters.bytes)
	}
}
