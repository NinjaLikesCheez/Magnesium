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

private func webhook() throws -> Provider {
	let json = """
		{"id":9,"name":"Example","implementation":"Webhook","fields":[
		{"name":"url","type":"textbox","value":"https://first.invalid/hook"},
		{"name":"headers","type":"keyValueList","privacy":"normal","advanced":true,
		"value":[{"key":"Authorization","value":"synthetic"}]}]}
		"""
	return Provider(try JSONDecoder().decode(Wire.self, from: Data(json.utf8)))
}

@Test(arguments: [Client.ProviderOperation.test, .save])
func savedWebhookHeadersCannotFollowChangedDestination(_ operation: Client.ProviderOperation) async throws {
	var draft = try webhook()
	draft.set("url", .text("https://second.invalid/hook"))
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { _ in
			Issue.record("Changed destination reached transport with saved headers")
			throw Failure.invalidResponse
		})
	await #expect(throws: Failure.validation([])) {
		try await client.submitProvider(draft, type: .notification, operation: operation)
	}
}

@Test(arguments: [false, true])
func byteDistinctWebhookDestinationStopsEveryRequest(nested: Bool) async throws {
	let saved = "https://first.invalid/caf\u{E9}"
	let edited = "https://first.invalid/cafe\u{301}"
	func value(_ text: String) -> Wire { nested ? .map(["paths": .list([.text(text)])]) : .text(text) }
	var rows = try webhook().resource["fields"].items
	rows[0]["value"] = value(saved)
	rows[0]["selectOptionsProviderAction"] = .text("choices")
	let header = rows[1]
	rows.append(header)
	var draft = Provider(.map(["id": .int(9), "fields": .list(rows)]))
	#expect(!draft.changedHeaderDestination)
	draft.set("url", value(edited))
	let data = try JSONEncoder().encode(draft.resource)
	let payload = Provider(try JSONDecoder().decode(Wire.self, from: data))
	let url = payload.value("url")
	let sent = nested ? url["paths"].items.first?.string : url.string
	#expect(sent?.utf8.elementsEqual(edited.utf8) == true)
	#expect(draft.changedHeaderDestination)
	let client = try Client(address: "https://example.invalid", key: { "test" }, transport: { _ in
		Issue.record("Changed destination reached transport")
		throw Failure.invalidResponse
	})
	for operation in [Client.ProviderOperation.test, .save] {
		await #expect(throws: Failure.validation([])) {
			try await client.submitProvider(draft, type: .notification, operation: operation)
		}
	}
	await #expect(throws: Failure.validation([])) {
		_ = try await client.providerOptions(draft, type: .notification, action: "choices")
	}
	let copies = draft.duplicate.fields.filter { $0.fieldName == "headers" }
	#expect(copies.count == 2)
	#expect(copies.allSatisfy { $0["value"] == .null })
	draft.set("url", value(saved))
	#expect(!draft.changedHeaderDestination)
}

@Test func keyValueListIsProtectedRegardlessOfName() throws {
	var rows = try webhook().resource["fields"].items
	let index = try #require(rows.firstIndex { $0.fieldName == "headers" })
	rows[index]["name"] = .text("extras")
	rows[index]["hidden"] = .text("hiddenIfNotSet")
	var draft = Provider(.map(["id": .int(9), "fields": .list(rows)]))
	draft.set("url", .text("https://first.invalid/other"))
	#expect(draft.changedHeaderDestination)
	#expect(draft.duplicate.value("extras") == .null)
	#expect(!draft.duplicate.changedHeaderDestination)
}

@Test func emptySavedHeadersAllowDestinationChanges() throws {
	var original = try webhook()
	original.set("headers", .list([]))
	var draft = Provider(original.resource)
	draft.set("url", .text("https://second.invalid/hook"))
	#expect(!draft.changedHeaderDestination)
}

@Test func duplicatedWebhookDropsPrivateHeadersOnly() throws {
	let original = try webhook()
	let headers = try #require(original.fields.first { $0.fieldName == "headers" })
	#expect(Provider.sensitive(headers))
	let copy = original.duplicate
	#expect(copy.serverID == nil)
	#expect(copy.value("headers") == .null)
	#expect(copy.value("url") == original.value("url"))
	#expect(!original.value("headers").items.isEmpty)
}

@Test(arguments: [Client.ProviderOperation.test, .save])
func restoredWebhookDestinationPreservesHeaders(_ operation: Client.ProviderOperation) async throws {
	var draft = try webhook()
	let expected = draft.value("headers")
	let url = draft.value("url")
	draft.set("url", .text("https://second.invalid/hook"))
	draft.set("url", url)
	draft.resource["name"] = .text("Renamed")
	let client = try Client(
		address: "https://example.invalid", key: { "test" },
		transport: { request in
			let endpoint = try #require(request.url)
			let body = try #require(request.httpBody)
			let payload = Provider(try JSONDecoder().decode(Wire.self, from: body))
			#expect(payload.value("headers") == expected)
			let response = try #require(HTTPURLResponse(url: endpoint, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data("{}".utf8), response)
		})
	try await client.submitProvider(draft, type: .notification, operation: operation)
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
