import Common
import CommonUI
import MagnesiumModule
import SwiftUI
import SwiftUINavigation

#if canImport(UIKit)
	import UIKit
#endif

struct TorrentRoot: View {
	let module: TorrentModule
	let menu: AnyView
	@Environment(\.scenePhase) private var scenePhase
	@State private var model = Model()
	@State private var restorationAttempt = 0

	var body: some View {
		@Bindable var model = model
		Group {
			if module.needsRestoration && !model.chooseServer {
				ModuleStack(menu: menu) { restoration }
			} else if module.isEnabled {
				// Keep polling while a detail covers the list. A new activation owns a fresh stack.
				ModuleStack(menu: menu) { module.entry }
					.task(id: scenePhase == .active ? module.refreshInterval : nil) {
						guard scenePhase == .active else { return }
						await module.poll()
					}
					.id(module.activation)
			} else {
				ModuleStack(menu: menu) { module.onboarding }
			}
		}
		.panel(item: $model.error.restore) { error in
			ErrorPanelCard(
				error: error, primaryButtonTitle: "Retry", primaryButtonAction: retryRestoration,
				secondaryButtonTitle: "Manage Servers", secondaryButtonAction: chooseServer
			)
		}
	}

	private var restoration: some View {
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
			try await module.restoreIfNeeded()
		} catch {
			guard !Task.isCancelled else { return }
			model.restorationFailed = true
			model.error = .restore(error)
		}
	}
}

extension TorrentRoot {
	@Observable
	final class Model {
		var restorationFailed = false
		var chooseServer = false
		var error: Error?

		@CasePathable
		enum Error: Hashable, Identifiable {
			case restore(TorrentPreferences.Error)

			var id: Self { self }
		}
	}
}
