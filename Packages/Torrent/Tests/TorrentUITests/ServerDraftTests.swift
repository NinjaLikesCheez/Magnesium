import Testing

@testable import TorrentUI

@Test func basicAuthenticationRequiresExplicitOptIn() {
	var draft = DelugeSettings()
	draft.basicAuthentication = .init(username: "proxy", password: "pass")
	#expect(!draft.isValid)
	draft.name = "Home"
	draft.password = "pass"
	draft.address = "example.org"
	#expect(!draft.isValid)
	draft.address = "https://example.org"
	#expect(draft.isValid)
	draft.basicAuthentication.enabled = false
	#expect(draft.basicAuthentication.toAPIClient() == nil)
	draft.basicAuthentication.password = ""
	#expect(draft.isValid)
	draft.basicAuthentication.enabled = true
	#expect(!draft.isValid)
}
