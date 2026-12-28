import Common
import Foundation
import Testing

@testable import TorrentTestSupport
@testable import TorrentUI

@MainActor
@Suite("Torrent navigation")
struct NavigationTests {
	@Test func onlyVisibleSelectionsAreActionable() {
		let rows = TestDataFactory.createMultipleTorrents(count: 2)
		let model = TorrentListView.Model()
		model.selections = Set(rows.map(\.id))
		#expect(model.targets(in: rows).count == 2)
		#expect(model.targets(in: [rows[1]]).map(\.id) == [rows[1].id])
		#expect(model.targets(in: []).isEmpty)
		model.resize(compact: true, visible: rows)
		#expect(model.destination == nil)
	}

	@Test func compactAndSplitUseTheSameLiveRow() {
		let row = TestDataFactory.createStandardTorrent()
		let model = TorrentListView.Model()
		model.activate(row, compact: true)
		if case let .detail(target) = model.destination {
			#expect(target === row)
		} else {
			Issue.record("Expected a compact detail")
		}
		model.resize(compact: false, visible: [row])
		#expect(model.destination == nil)
		#expect(model.selections == [row.id])
		model.resize(compact: true, visible: [row])
		if case let .detail(target) = model.destination {
			#expect(target === row)
		} else {
			Issue.record("Expected a compact detail")
		}
		#expect(model.selections.isEmpty)
		model.resize(compact: false, visible: [TestDataFactory.createStandardTorrent()])
		#expect(model.selections.isEmpty)
	}

	@Test func editingActiveServerReplacesItsManager() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let preferences = TorrentPreferences(userDefaults: defaults, keychain: InMemoryKeychain())
		let client = MockTorrentClient()
		let module = TorrentModule(preferences: preferences) { _ in client }
		let server = TestDataFactory.createServer()
		try module.session.setServer(server)
		let previous = module.manager
		client.refreshResult = ([TestDataFactory.createStandardTorrent()], [])
		try await previous.refresh()
		#expect(previous.torrents.count == 1)
		try module.session.setServer(server)
		#expect(module.manager !== previous)
		#expect(module.manager.torrents.isEmpty)
		try module.reset()
		#expect(!module.isEnabled)
	}
}
