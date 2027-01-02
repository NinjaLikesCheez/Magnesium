import Foundation
import MagnesiumModule
import SwiftUI
import Testing
import UIKit

@testable import Magnesium

@Suite @MainActor struct IntegrationLifecycleTests {
	@Test(.tags(.integrationRename)) func removalRequiresConfirmationAndFollowsTheInstallationAfterReordering() throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let loads = Loads()
		let store = IntegrationStore(catalog: [loads.definition], defaults: defaults)
		let other = try #require(store.add("radarr"))
		let active = try #require(store.add("radarr"))
		store.rename(active.id, to: "Cinema")
		let model = SettingsListView.Model()
		model.requestRemoval(at: [1], in: store)
		#expect(model.removal?.name == "Cinema")
		model.removal = nil
		#expect(store.selected === active)
		#expect(loads.cleaned.isEmpty)

		model.requestRemoval(at: [1], in: store)
		let request = try #require(model.removal)
		#expect(request.message.contains("credentials and preferences"))
		#expect(request.message.contains("Remote data is unchanged"))
		store.move(from: [1], to: 0)
		model.confirmRemoval(request, in: store)
		#expect(loads.cleaned == [active.id])
		#expect(store.selected === other)
		let replacement = try #require(store.add("radarr"))
		store.rename(replacement.id, to: "Cinema")
		model.confirmRemoval(request, in: store)
		#expect(store.selected === replacement)
		#expect(loads.cleaned == [active.id])
		#expect(!model.removalFailed)
	}

	@Test func switchingInstallationsCancelsTheDisappearingRootLoad() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let loads = Loads()
		let store = IntegrationStore(catalog: [loads.definition], defaults: defaults)
		let other = try #require(store.add("radarr"))
		let active = try #require(store.add("radarr"))
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		window.rootViewController = UIHostingController(rootView: AppView().environment(store))
		window.isHidden = false
		defer {
			window.isHidden = true
			window.rootViewController = nil
		}

		try await waitUntil { loads.started.contains(active.id) }
		try #require(loads.cancelled.isEmpty && loads.disappeared.isEmpty)
		store.select(other.id)
		try await waitUntil {
			loads.started.contains(other.id) && loads.cancelled.contains(active.id) && loads.disappeared.contains(active.id)
		}
		#expect(!loads.cancelled.contains(other.id))
		#expect(store.selected === other)
	}

	private func waitUntil(_ condition: () -> Bool) async throws {
		let deadline = ContinuousClock.now + .seconds(5)
		while !condition() && ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(10))
		}
		try #require(condition())
	}
}

@MainActor private final class Loads {
	var started: Set<UUID> = []
	var disappeared: Set<UUID> = []
	var cancelled: Set<UUID> = []
	var cleaned: [UUID] = []

	var definition: ModuleDefinition {
		ModuleDefinition(
			id: "radarr", title: "Radarr", icon: Image(systemName: "film"), summary: "Movies", allowsMultiple: true,
			cleanup: { self.cleaned.append($0) }, make: { LoadingModule(id: $0, loads: self) })
	}
}

// Both roots deliberately have the same type and no task ID: only AppView supplies installation identity.
private struct LoadingModule: MagnesiumFeatureModule {
	let id: UUID
	let loads: Loads
	var settings: some View { EmptyView() }

	func root(name: String, menu: AnyView) -> some View {
		Text(name)
			.onDisappear { loads.disappeared.insert(id) }
			.task {
				loads.started.insert(id)
				do {
					try await Task.sleep(for: .seconds(30))
				} catch is CancellationError where Task.isCancelled {
					loads.cancelled.insert(id)
				} catch {
					Issue.record(error)
				}
			}
	}
}
