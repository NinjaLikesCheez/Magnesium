import Combine
import Common
import Foundation
import SonarrAPI
import Testing

@testable import SonarrUI

@MainActor @Test func isolatedRecordsAndLateProbe() async throws {
	let store = InMemoryKeychain()
	let first = Vault(id: UUID(), store: store)
	let second = Vault(id: UUID(), store: store)
	let original = Credentials(address: "https://example.invalid", secret: UUID().uuidString)
	try first.save(original)
	try second.save(original)
	let editor = Editor(vault: first)
	editor.restore()
	await editor.test { _ in
		editor.draft.secret = UUID().uuidString
		return try JSONDecoder().decode(Status.self, from: Data(#"{"appName":"Sonarr","version":"4.0"}"#.utf8))
	}
	#expect(editor.verified == nil)
	#expect(!editor.commit())
	#expect(try first.load() == original)
	try first.forget()
	#expect(try first.load() == nil)
	#expect(try second.load() == original)
}

private final class FailingStore: Keychain {
	let backing = InMemoryKeychain()
	var locked = false
	var changePublisher: AnyPublisher<KeychainChange, Never> { backing.changePublisher }
	func data(for query: KeychainQuery) throws(KeychainError) -> Data? {
		if locked { throw .unknown }
		return backing.data(for: query)
	}
	func set(_ data: Data, for query: KeychainQuery) throws(KeychainError) {
		if locked { throw .unknown }
		backing.set(data, for: query)
	}
	func removeData(for query: KeychainQuery) throws(KeychainError) {
		if locked { throw .unknown }
		backing.removeData(for: query)
	}
}
@MainActor @Test func interruptedReplacementKeepsWorkingRecord() async throws {
	let store = FailingStore()
	let vault = Vault(id: UUID(), store: store)
	let original = Credentials(address: "https://example.invalid", secret: UUID().uuidString)
	try vault.save(original)
	let editor = Editor(vault: vault)
	editor.restore()
	editor.draft.secret = UUID().uuidString
	await editor.test { _ in
		try JSONDecoder().decode(Status.self, from: Data(#"{"appName":"Sonarr","version":"4.0"}"#.utf8))
	}
	store.locked = true
	#expect(editor.verified != nil)
	#expect(!editor.commit())
	let reopened = Editor(vault: vault)
	reopened.restore()
	#expect(reopened.locked)
	store.locked = false
	reopened.restore()
	#expect(reopened.draft == original)
}
