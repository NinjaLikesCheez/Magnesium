import Testing

@testable import TautulliUI

@MainActor @Suite struct AudiencePrivacyTests {
	@Test func authenticationAndBackground() async {
		let lock = AudienceView.Lock()
		#expect(!lock.revealed)
		await lock.unlock { false }
		#expect(!lock.revealed)
		await lock.unlock { true }
		#expect(lock.revealed)
		lock.hide()
		#expect(!lock.revealed)
		await lock.unlock {
			lock.hide()
			return true
		}
		#expect(!lock.revealed)
	}

	@Test func lookupRequiresExplicitConsentAndExpiresOnLock() async {
		let lock = AudienceView.Lock()
		let lookup = AudienceAccess.Lookup()
		var calls = 0
		await lock.unlock { true }
		await lookup.perform(lock: lock) { _, _ in
			calls += 1; return nil
		}
		#expect(calls == 0)
		lookup.propose("8.8.8.8", ownership: false, lock: lock)
		#expect(calls == 0)
		lock.hide()
		await lock.unlock { true }
		await lookup.perform(lock: lock) { _, _ in
			calls += 1; return nil
		}
		#expect(calls == 0)
		lookup.propose("8.8.8.8", ownership: true, lock: lock)
		await lookup.perform(lock: lock) { _, ownership in
			#expect(ownership)
			calls += 1
			return nil
		}
		#expect(calls == 1)
	}
}
