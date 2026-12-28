//
//  CompactTorrentsView.swift
//  Magnesium
//
//  Created by ninji on 25/06/2025.
//

import Common
import CommonUI
import SwiftUI
import SwiftUINavigation

public struct TorrentsListFlow: View {
	@State public var model: TorrentListView.Model = .init()

	let session: TorrentSession
	let preferences: TorrentPreferences
	let manager: TorrentManager

	public init(session: TorrentSession, preferences: TorrentPreferences, manager: TorrentManager) {
		self.session = session
		self.preferences = preferences
		self.manager = manager
	}

	private var selectedDetailStillExists: Bool {
		guard case let .detail(row) = model.destination else { return true }
		return manager.torrents[row.id] === row
	}

	public var body: some View {
		@Bindable var model = model

		TorrentNavigationView()
			.onChange(of: selectedDetailStillExists) { _, _ in
				if case let .detail(row) = model.destination, manager.torrents[row.id] !== row {
					model.destination = nil
				}
			}
			.navigationDestination(item: $model.destination.detail) { $torrent in
				TorrentDetailView(torrent: torrent)
					.environment(manager)
			}
			.panel(item: $model.error) { error in
				switch error {
				case let .clientError(failure): ErrorPanelCard(error: failure) { model.error = nil }
				case let .fileImportError(failure): ErrorPanelCard(error: failure) { model.error = nil }
				}
			}
			.environment(manager)
			.environment(model)
			.environment(preferences)
			.environment(session)
	}
}
