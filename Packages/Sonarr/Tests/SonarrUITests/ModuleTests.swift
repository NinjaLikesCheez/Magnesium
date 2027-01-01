import Common
import Foundation
import MagnesiumModule
import Testing

@testable import SonarrUI

@MainActor @Test func stableCatalogKey() {
	#expect(ModuleDefinition.sonarr.id == "sonarr")
}

@MainActor @Test(.tags(.integrationRename)) func restorePreviewAndRemoveOnlySelectedRecord() throws {
	let suite = UUID().uuidString
	let defaults = try #require(UserDefaults(suiteName: suite))
	defer { defaults.removePersistentDomain(forName: suite) }
	let keychain = InMemoryKeychain()
	let catalog: [ModuleDefinition] = [.sonarr(store: keychain)]
	let host = IntegrationStore(catalog: catalog, defaults: defaults)
	let first = try #require(host.add("sonarr"))
	let second = try #require(host.add("sonarr"))
	host.rename(first.id, to: "Home")
	host.move(from: IndexSet(integer: 1), to: 0)
	let restored = IntegrationStore(catalog: catalog, defaults: defaults)
	#expect(restored.installed.map(\.id) == [second.id, first.id])
	let vault = Vault(id: second.id, store: keychain)
	let session = Session(vault: vault)
	#expect(!session.restored)
	session.restore()
	#expect(session.restored && session.client == nil)
	try vault.save(Credentials(address: "https://example.invalid", secret: UUID().uuidString))
	let revision = session.revision
	session.reconnect()
	#expect(session.client != nil && session.revision != revision)
	#expect(restored.remove(second.id))
	#expect(try vault.load() == nil)
	#expect(restored.selected?.name == "Home")
}
