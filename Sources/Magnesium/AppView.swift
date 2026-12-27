//
//  AppTabs.swift
//  Magnesium
//
//  Created by ninji on 03/11/2025.
//

import Common
import CommonUI
import SwiftUI
import SwiftUINavigation
import TorrentUI

#if canImport(UIKit)
	import UIKit
#endif

struct AppView: View {
	@Environment(AppModules.self) var modules
	@Environment(\.scenePhase) private var scenePhase

	@State private var model = Model()
	@State private var restorationAttempt = 0

	private var appState: AppState {
		if modules.torrent.needsRestoration && !model.chooseServer { return .resuming }
		return modules.torrent.isEnabled ? .onboarded : .unboarded
	}

	var body: some View {
		@Bindable var model = model

		Group {
			switch appState {
			case .unboarded:
				NavigationStack {
					modules
						.torrent
						.onboarding
				}
			case .onboarded:
				NavigationStack {
					modules
						.torrent
						.entry
						.toolbar {
							#if os(macOS)
								ToolbarItem(placement: .primaryAction) {
									Button {
										model.sheet = .settings
									} label: {
										Label("Settings", systemImage: "gear").labelStyle(.iconOnly)
									}
								}
							#else
								ToolbarItem(placement: .topBarLeading) {
									Button {
										model.sheet = .settings
									} label: {
										Label("Settings", systemImage: "gear").labelStyle(.iconOnly)
									}
								}
							#endif
						}
				}
				// Keep polling while a compact detail covers the list. A new connection
				// owns a fresh navigation stack even when the server ID stays the same.
				.task(id: scenePhase == .active ? modules.torrent.refreshInterval : nil) {
					guard scenePhase == .active else { return }
					await modules.torrent.poll()
				}
				.id(modules.torrent.activation)
				.sheet(item: $model.sheet) { sheet in
					switch sheet {
					case .settings:
						SettingsFlow().environment(modules)
					}
				}
			case .resuming:
				Group {
					if model.restorationFailed {
						ContentUnavailableView {
							Label("Couldn’t Restore Connection", systemImage: "server.rack")
						} actions: {
							Button("Retry", action: retryRestoration)
							Button("Manage Servers", action: chooseServer)
						}
					} else {
						ProgressView("Restoring connection")
					}
				}
				.containerRelativeFrame([.horizontal, .vertical])
				.task(id: scenePhase == .active ? restorationAttempt : nil) {
					await restoreSession()
				}
				#if canImport(UIKit)
					.onReceive(
						NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
					) { _ in
						restorationAttempt += 1
					}
				#endif
			case .error(let error):
				ContentUnavailableView(
					"Error: \(error.localizedDescription)",
					image: "exclamationmark.triangle"
				)
			}
		}
		.onChange(of: modules.torrent.isEnabled) { _, enabled in
			if !enabled { model.sheet = nil }
		}
		.panel(item: $model.error.restore) { error in
			ErrorPanelCard(
				error: error, primaryButtonTitle: "Retry", primaryButtonAction: retryRestoration,
				secondaryButtonTitle: "Manage Servers", secondaryButtonAction: chooseServer
			)
		}
	}

	private func retryRestoration() {
		model.error = nil
		restorationAttempt += 1
	}

	private func chooseServer() {
		model.error = nil
		model.chooseServer = true
	}

	private func restoreSession() async {
		guard scenePhase == .active else { return }
		model.error = nil
		model.restorationFailed = false
		do {
			try await modules.torrent.restoreIfNeeded()
		} catch {
			guard !Task.isCancelled else { return }
			model.restorationFailed = true
			model.error = .restore(error)
		}
	}
}

extension AppView {
	@Observable
	final class Model {
		var restorationFailed = false
		var chooseServer = false
		var sheet: Sheet?
		var error: Error?

		init() {}

		@CasePathable
		enum Sheet: Hashable, Identifiable {
			case settings

			var id: Self { self }
		}

		@CasePathable
		enum Error: Hashable, Identifiable {
			case restore(TorrentPreferences.Error)

			var id: Self { self }
		}
	}
}
