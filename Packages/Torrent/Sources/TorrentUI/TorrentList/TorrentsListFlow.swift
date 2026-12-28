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

	@Environment(\.scenePhase) private var scenePhase
	let session: TorrentSession
	let preferences: TorrentPreferences
	let manager: TorrentManager

	public init(session: TorrentSession, preferences: TorrentPreferences, manager: TorrentManager) {
		self.session = session
		self.preferences = preferences
		self.manager = manager
	}

	public var body: some View {
		@Bindable var model = model

		TorrentNavigationView()
			.navigationDestination(item: $model.destination.detail) { $torrent in
				TorrentDetailView(torrent: torrent)
					.environment(manager)
			}
			.panel(item: $model.error.clientError) { error in
				ErrorPanelCard(
					error: error,
					primaryButtonAction: { model.error = nil }
				)
			}
			.panel(item: $model.error.fileImportError) { error in
				PanelCard(
					title: "File Import Error",
					systemName: "square.and.arrow.down.badge.xmark",
					subtitle: error.message,
					primaryButtonAction: { model.error = nil }
				)
			}
			.environment(manager)
			.task(id: scenePhase == .active ? preferences.autoRefreshInterval : nil) {
				guard scenePhase == .active else { return }
				await manager.poll(interval: preferences.autoRefreshInterval)
			}
			.environment(model)
			.environment(preferences)
			.environment(session)
	}
}
