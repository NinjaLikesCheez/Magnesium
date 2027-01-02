import Foundation
import MagnesiumModule
import SwiftUI
import Testing

@testable import RadarrUI

@Suite @MainActor struct ModuleTests {
	private let vault = VaultDouble()

	@Test(.tags(.integrationRename)) func previewUpgradePreservesIdentityAndOpensOnlyOnDemand() throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let preview = ModuleDefinition.preview(
			id: "radarr", title: "Radarr", icon: Image(systemName: "film"), summary: "Movies")
		let old = IntegrationStore(catalog: [preview], defaults: defaults)
		let first = try #require(old.add("radarr"))
		let second = try #require(old.add("radarr"))
		old.rename(first.id, to: "Cinema")
		old.move(from: [1], to: 0)
		old.select(first.id)

		let definition = ModuleDefinition.radarr(defaults: defaults, store: vault)
		let host = IntegrationStore(catalog: [definition], defaults: defaults)
		#expect(!definition.isPreview)
		#expect(definition.allowsMultiple)
		#expect(host.installed.map(\.id) == [second.id, first.id])
		let current = try #require(host.selected)
		#expect(current.id == first.id)
		#expect(current.name == "Cinema")
		#expect(vault.reads == 0)
		_ = current.settings
		#expect(vault.reads == 1)
		host.rename(current.id, to: "Films")
		host.move(from: [1], to: 0)
		_ = current.root(menu: EmptyView())
		#expect(vault.reads == 1)
		#expect(host.installed.first === current)
		#expect(host.selected?.name == "Films")
	}

	@Test func removalCleansOnlyTheSelectedInstallationEvenBeforeOpening() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let host = IntegrationStore(catalog: [.radarr(defaults: defaults, store: vault)], defaults: defaults)
		let other = try #require(host.add("radarr"))
		let active = try #require(host.add("radarr"))
		for item in host.installed {
			let session = RadarrSession(installationID: item.id, store: vault, transport: Probe())
			try await configure(session)
			defaults.set(Data([1]), forKey: TabLayout.key(item.id))
			defaults.set(Data([1]), forKey: MovieChoices.key(item.id))
		}
		vault.locked = true
		#expect(!host.remove(active.id))
		#expect(host.selected === active)
		#expect(defaults.data(forKey: TabLayout.key(active.id)) != nil)
		#expect(defaults.data(forKey: MovieChoices.key(active.id)) != nil)
		vault.locked = false
		#expect(host.remove(active.id))
		#expect(host.selected === other)
		#expect(defaults.data(forKey: TabLayout.key(active.id)) == nil)
		#expect(defaults.data(forKey: TabLayout.key(other.id)) != nil)
		#expect(defaults.data(forKey: MovieChoices.key(active.id)) == nil)
		#expect(defaults.data(forKey: MovieChoices.key(other.id)) != nil)
		#expect(!RadarrSession(installationID: active.id, store: vault).isConfigured)
		#expect(RadarrSession(installationID: other.id, store: vault).isConfigured)
	}

	@Test func setupAndForgetChangeTheRootWithoutReplacingTheSession() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let session = RadarrSession(installationID: UUID(), store: vault, transport: Probe())
		let module = RadarrModule(session: session, defaults: defaults)
		#expect(module.destination == .setup)
		try await configure(session)
		#expect(module.destination == .tabs)
		#expect(ConnectionForm.Model(session: session).forget())
		#expect(module.destination == .setup)
	}

	@Test func switchingPreservesSessionUntilRemoval() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		var opened: [UUID: RadarrSession] = [:]
		let definition = ModuleDefinition.radarr(defaults: defaults, store: vault) { id, store in
			let session = RadarrSession(installationID: id, store: store, transport: Probe())
			opened[id] = session
			return session
		}
		let host = IntegrationStore(catalog: [definition], defaults: defaults)
		let other = try #require(host.add("radarr"))
		let active = try #require(host.add("radarr"))
		_ = active.root(menu: EmptyView())
		let session = try #require(opened[active.id])
		try await configure(session)
		host.select(other.id)
		_ = other.root(menu: EmptyView())
		#expect(host.selected === other)
		#expect(opened[other.id]?.isConfigured == false)
		host.select(active.id)
		#expect(host.selected === active)
		_ = active.root(menu: EmptyView())
		#expect(opened[active.id] === session)
		let status = try await session.withClient { try await $0.systemStatus() }
		#expect(status.appName == "Radarr")
		let editor = ConnectionForm.Model(session: session)
		await editor.test()
		let generation = session.generation
		vault.locked = true
		#expect(!host.remove(active.id))
		#expect(host.selected === active)
		#expect(!session.isConfigured)
		#expect(session.generation != generation)
		#expect(session.locked)
		vault.locked = false
		session.restore()
		#expect(session.isConfigured)
		#expect(!editor.save())
		#expect(host.remove(active.id))
		#expect(!session.isConfigured)
		#expect(host.selected === other)
	}

	@Test func layoutRepairsInvalidOrderAndKeepsOneAvailableTab() throws {
		#expect(RadarrTab.allCases == [.movies, .calendar, .queue, .wanted, .history])
		var layout = TabLayout(order: ["queue", "movies", "movies", "removed"], hidden: ["calendar"])
		let data = try JSONEncoder().encode(layout)
		layout = TabLayout.read(data, available: ["movies", "calendar", "queue"])
		#expect(layout.order == ["queue", "movies", "calendar"])
		#expect(layout.visible == ["queue", "movies"])
		layout.toggle("movies")
		layout.toggle("queue")
		#expect(layout.visible == ["queue"])
		let saved = try JSONEncoder().encode(layout)
		#expect(TabLayout.read(saved, available: ["movies"]).visible == ["movies"])
		#expect(TabLayout.read(saved).visible == ["queue", "wanted", "history"])
		#expect(TabLayout.read(Data()).visible == ["movies", "calendar", "queue", "wanted", "history"])
		let legacy = try JSONEncoder().encode(TabLayout(order: ["movies"], hidden: []))
		#expect(TabLayout.read(legacy).visible == ["movies", "calendar", "queue", "wanted", "history"])
	}

	private func configure(_ session: RadarrSession) async throws {
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
	}
}
