import Foundation
import SonarrAPI
import Testing

@testable import SonarrUI

private func fixtureProvider() throws -> Provider {
	let json = """
		{"id":5,"name":"First","implementation":"Mock","configContract":"Settings",
		"fields":[{"order":3,"name":"unknown","value":{"future":true}},{"order":1,"name":"key",
		"privacy":"apiKey","value":"********"},{"order":2,"name":"folder","value":"test"}]}
		"""
	return Provider(try JSONDecoder().decode(Wire.self, from: Data(json.utf8)))
}

@Test func editingOtherFieldsPreservesSecretsAndUnknownValues() async throws {
	var item = try fixtureProvider()
	item.set("folder", .text("shows"))
	#expect(item.fields.map(\.fieldName) == ["key", "folder", "unknown"])
	#expect(item.duplicate.value("key") == .null)
	#expect(item.value("key") == .text("********"))
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			#expect(url.path == "/api/v3/indexer/test")
			let body = try #require(request.httpBody)
			let payload = Provider(try JSONDecoder().decode(Wire.self, from: body))
			#expect(payload.value("unknown")["future"].enabled)
			#expect(payload.value("key").string == "********")
			#expect(payload.value("folder").string == "shows")
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data("{}".utf8), response)
		})
	try await client.submitProvider(item, type: .indexer, operation: .test)
}
@Test func explicitClearIsDistinctFromCancellingReplacement() throws {
	var draft = try fixtureProvider()
	let original = draft.value("key")
	draft.editSecret("key", original: original, edit: .clear)
	#expect(draft.value("key") == .text(""))
	draft.editSecret("key", original: original, edit: .unchanged)
	#expect(draft.value("key") == .text("********"))
}

private func roundTrip(_ draft: Provider) throws -> Provider {
	let data = try JSONEncoder().encode(draft.resource)
	return Provider(try JSONDecoder().decode(Wire.self, from: data))
}

@Test(arguments: [Wire.int(7), .text("7"), .flag(false)])
func scalarChoiceRetainsWireType(_ choice: Wire) throws {
	var draft = Provider(.map(["fields": .list([
		.map(["name": .text("mode"), "type": .text("select"), "value": .int(1)])
	])]))
	draft.set("mode", choice)
	let saved = try roundTrip(draft)
	#expect(saved.value("mode") == choice)
}

@Test func multiselectRetainsTypedValuesAndEmptyList() throws {
	var draft = Provider(.map(["fields": .list([
		.map(["name": .text("tags"), "type": .text("tagSelect"), "value": .list([])])
	])]))
	draft.set("tags", .list([.int(7), .text("7")]))
	draft = try roundTrip(draft)
	#expect(draft.value("tags") == .list([.int(7), .text("7")]))
	draft.set("tags", .list([.text("7")]))
	draft = try roundTrip(draft)
	#expect(draft.value("tags") == .list([.text("7")]))
	draft.set("tags", .list([]))
	draft = try roundTrip(draft)
	#expect(draft.value("tags") == .list([]))
}

@Test func hiddenIfNotSetSecretCanBeRestoredAfterClear() throws {
	let json = """
		{"id":5,"fields":[{"name":"key","privacy":"apiKey","hidden":"hiddenIfNotSet","value":"********"}]}
		"""
	var draft = Provider(try JSONDecoder().decode(Wire.self, from: Data(json.utf8)))
	let original = draft.resource
	let saved = draft.value("key")
	draft.editSecret("key", original: saved, edit: .clear)
	let cleared = try roundTrip(draft)
	let field = try #require(cleared.fields.first)
	#expect(field["hidden"] == .text("hiddenIfNotSet"))
	#expect(field["value"] == .text(""))
	#expect(Provider.sensitive(field))
	draft.editSecret("key", original: saved, edit: .unchanged)
	let restored = try roundTrip(draft)
	#expect(restored.resource == original)
}

@MainActor @Test func staleOptionsAndMixedTestResults() async throws {
	let options = FieldOptions()
	await options.load {
		options.reset()
		return [.text("late")]
	}
	#expect(options.choices == nil)
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			#expect(url.path == "/api/v3/notification/testall")
			let response = try #require(HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil))
			return (Data(#"[{"id":1,"isValid":true},{"id":2,"isValid":false}]"#.utf8), response)
		})
	let results = try await client.testProviders(.notification)
	#expect(results.map(\.passed) == [true, false])
}
@Test func eventsRespectCapabilitiesAndKeepDormantValues() {
	var settings = Wire.map(["supportsOnUpgrade": .flag(true), "onUpgrade": .flag(true), "onGrab": .flag(true)])
	#expect(!ConnectEvent.onUpgrade.available(settings))
	#expect(ConnectEvent.active(settings).isEmpty)
	settings["supportsOnDownload"] = .flag(true)
	settings["onDownload"] = .flag(true)
	#expect(ConnectEvent.active(settings) == [.onDownload, .onUpgrade])
	settings["onDownload"] = .flag(false)
	#expect(ConnectEvent.active(settings).isEmpty)
	#expect(settings["onUpgrade"].enabled)
}
@Test func metadataTemplatesDoNotShareValues() async throws {
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let url = try #require(request.url)
			#expect(url.path == "/api/v3/metadata/schema")
			let json = """
				[{"implementation":"A","fields":[{"name":"artwork","value":false}]},
				{"implementation":"B","fields":[{"name":"artwork","value":false}]}]
				"""
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(json.utf8), response)
		})
	var items = try await client.providers(.metadata, templates: true)
	try #require(items.count == 2)
	items[0].set("artwork", .flag(true))
	#expect(items[0].value("artwork").enabled)
	#expect(!items[1].value("artwork").enabled)
}
