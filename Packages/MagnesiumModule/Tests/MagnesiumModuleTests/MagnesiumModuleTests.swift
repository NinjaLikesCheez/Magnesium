import Foundation
import SwiftUI
import Testing

@testable import MagnesiumModule

@MainActor
@Suite("Integration lifecycle")
struct MagnesiumModuleTests {
	private let suite = UUID().uuidString
	private let defaults: UserDefaults
	private let shows = ModuleDefinition.preview(id: "shows", title: "Series", icon: Image(systemName: "tv"), summary: "")
	private let movies = ModuleDefinition.preview(
		id: "movies", title: "Movies", icon: Image(systemName: "film"), summary: "")

	init() throws {
		defaults = try #require(UserDefaults(suiteName: suite))
	}

	private func launch() -> IntegrationStore {
		IntegrationStore(catalog: [shows, movies], defaults: defaults)
	}

	@Test func installationAndRemovalSurviveRelaunch() throws {
		defer { defaults.removePersistentDomain(forName: suite) }
		let store = launch()
		#expect(store.selected == nil)
		#expect(store.add("unsupported") == nil)
		let first = try #require(store.add("shows"))
		let second = try #require(store.add("movies"))
		let third = try #require(store.add("shows"))
		#expect(store.selected === third)
		store.select(first.id)
		store.remove(second.id)
		store.select(second.id)
		#expect(launch().selected?.id == first.id)
		store.remove(first.id)
		#expect(launch().selected?.id == third.id)
		store.remove(third.id)
		#expect(launch().installed.isEmpty)
		#expect(launch().selected == nil)
	}

	@Test func reorderKeepsIdentityAndRestoresSelectionIndependentlyOfCatalogOrder() throws {
		defer { defaults.removePersistentDomain(forName: suite) }
		let store = launch()
		let first = try #require(store.add("shows"))
		let second = try #require(store.add("movies"))
		let third = try #require(store.add("shows"))
		let fourth = try #require(store.add("movies"))
		store.select(second.id)
		store.move(from: [0, 2], to: 4)
		#expect(store.installed.map(\.id) == [second.id, fourth.id, first.id, third.id])
		store.move(from: [3], to: 0)
		#expect(store.selected === second)
		let restored = IntegrationStore(catalog: [movies, shows], defaults: defaults)
		#expect(restored.installed.map(\.id) == [third.id, second.id, fourth.id, first.id])
		#expect(restored.selected?.id == second.id)
		restored.remove(second.id)
		#expect(launch().selected?.id == third.id)
	}

	@Test(.tags(.integrationRename)) func duplicateLabelsAndInvalidEditsCannotMakeInstancesAmbiguous() throws {
		defer { defaults.removePersistentDomain(forName: suite) }
		let store = launch()
		let first = try #require(store.add("shows"))
		let second = try #require(store.add("shows"))
		#expect(first.id != second.id)
		#expect(first.name != second.name)
		store.rename(second.id, to: "  Kids  ")
		store.rename(first.id, to: " kids")
		store.rename(first.id, to: "  \n")
		store.move(from: [2], to: 0)
		store.move(from: [0], to: 3)
		store.remove(UUID())
		#expect(launch().installed.map(\.name) == ["Series", "Kids"])
		#expect(launch().selected?.id == second.id)
	}

	@Test func singleInstallationMigrationRunsOnceEvenAfterExplicitRemoval() throws {
		defer { defaults.removePersistentDomain(forName: suite) }
		var migrations = 0
		let legacy = ModuleDefinition(
			id: "legacy", title: "Existing", icon: Image(systemName: "tray"), summary: "",
			migrate: {
				migrations += 1
				return true
			}, make: { _ in Probe() }
		)
		let store = IntegrationStore(catalog: [legacy, shows], defaults: defaults)
		let migrated = try #require(store.selected)
		#expect(store.add("legacy") == nil)
		#expect(store.available.map(\.id) == ["shows"])
		store.remove(migrated.id)
		let restored = IntegrationStore(catalog: [legacy, shows], defaults: defaults)
		#expect(restored.installed.isEmpty)
		#expect(migrations == 1)
		let replacement = try #require(restored.add("legacy"))
		#expect(replacement.id != migrated.id)
	}

	@Test func missingFeaturesAndDamagedRowsDoNotLoseValidInstallations() throws {
		defer { defaults.removePersistentDomain(forName: suite) }
		let store = launch()
		let valid = try #require(store.add("shows"))
		store.add("movies")
		let key = "magnesium.integrations.v1"
		var snapshot = try #require(defaults.dictionary(forKey: key))
		var items = try #require(snapshot["items"] as? [[String: String]])
		items += [items[0], ["module": "shows", "id": "bad-id"], [:]]
		snapshot["items"] = items
		defaults.set(snapshot, forKey: key)
		let restricted = IntegrationStore(catalog: [shows], defaults: defaults)
		#expect(restricted.installed.map(\.id) == [valid.id])
		#expect(restricted.selected?.id == valid.id)
		#expect(launch().installed.count == 2)
	}

	@Test func rootsAndSettingsShareOneLazySessionPerInstallation() throws {
		defer { defaults.removePersistentDomain(forName: suite) }
		var requests: [UUID] = []
		let feature = ModuleDefinition(
			id: "probe", title: "Probe", icon: Image(systemName: "tray"), summary: "", allowsMultiple: true
		) { id in
			requests.append(id)
			return Probe()
		}
		let store = IntegrationStore(catalog: [feature], defaults: defaults)
		let first = try #require(store.add("probe"))
		let second = try #require(store.add("probe"))
		#expect(requests.isEmpty)
		_ = second.root(menu: EmptyView())
		_ = first.settings
		store.move(from: [0], to: 2)
		store.select(first.id)
		_ = store.selected?.root(menu: EmptyView())
		_ = second.settings
		#expect(requests == [second.id, first.id])
	}

	@Test func switchingRetainsTheSessionUntilRemoval() throws {
		defer { defaults.removePersistentDomain(forName: suite) }
		weak var session: Probe?
		let feature = ModuleDefinition(id: "probe", title: "Probe", icon: Image(systemName: "tray"), summary: "") { _ in
			let instance = Probe()
			session = instance
			return instance
		}
		let store = IntegrationStore(catalog: [feature, shows], defaults: defaults)
		let id = try #require(store.add("probe")?.id)
		_ = store.selected?.settings
		store.add("shows")
		#expect(session != nil)
		store.remove(id)
		#expect(session == nil)
	}

	private final class Probe: MagnesiumFeatureModule {
		func root(name: String, menu: AnyView) -> some View { Text(name) }
		var settings: some View { EmptyView() }
	}
}
