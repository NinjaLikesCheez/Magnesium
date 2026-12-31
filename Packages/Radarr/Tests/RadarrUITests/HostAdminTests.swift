import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor HostProbe: RadarrTransport {
	enum Failure: CaseIterable { case unauthorized, timeout, restart, certificate }
	let failure: Failure?
	private(set) var writes = 0
	private(set) var checks = 0
	private var revoked: String?
	private var resource: [String: FilterValue] = [
		"id": .integer(1), "instanceName": .text("Radarr"), "urlBase": .text("/movies"),
		"launchBrowser": .flag(false), "analyticsEnabled": .flag(false), "proxyBypassLocalAddresses": .flag(true),
		"updateAutomatically": .flag(false), "updateMechanism": .text("builtIn"), "logSizeLimit": .integer(1),
		"backupInterval": .integer(3), "certificateValidation": .text("enabled"), "trustCgnatIpAddresses": .flag(false),
		"port": .integer(7878), "bindAddress": .text("*"), "enableSsl": .flag(false), "sslPort": .integer(9898),
		"authenticationMethod": .text("forms"), "authenticationRequired": .text("enabled"),
		"password": .text("********"), "oidcClientSecret": .text("********"), "apiKey": .text(UUID().uuidString),
		"proxyEnabled": .flag(false), "proxyType": .text("http"), "proxyPort": .integer(8080),
		"proxyHostname": .text("proxy.invalid"), "proxyPassword": .text("********"), "backupRetention": .integer(5),
	]

	init(_ failure: Failure? = nil) { self.failure = failure }

	func changePort() { resource["port"] = .integer(8989) }
	func omitSchedule() { resource["backupInterval"] = nil }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		#expect(url.host == "server.invalid")
		var status = 200
		let data: Data
		switch (request.httpMethod, url.path) {
		case ("GET", "/movies/api/v3/system/status"), ("GET", "/new/api/v3/system/status"):
			checks += 1
			if let revoked, request.value(forHTTPHeaderField: "X-Api-Key") == revoked { status = 401 }
			if checks > 1, failure == .certificate { throw URLError(.serverCertificateUntrusted) }
			if checks > 1, failure == .restart { throw URLError(.cannotConnectToHost) }
			data = Data(#"{"appName":"Radarr","version":"7.1.2.11103"}"#.utf8)
		case ("GET", "/movies/api/v3/config/host"):
			data = try JSONEncoder().encode(resource)
		case ("PUT", "/movies/api/v3/config/host/1"):
			writes += 1
			let body = try JSONDecoder().decode([String: FilterValue].self, from: request.httpBody ?? Data())
			var expected = resource
			expected["apiKey"] = nil
			expected["urlBase"] = .text("/new")
			let preserved = body == expected
			#expect(preserved)
			resource["urlBase"] = .text("/new")
			if failure == .restart { throw URLError(.networkConnectionLost) }
			status = 202
			data = try JSONEncoder().encode(resource)
		case ("POST", "/movies/api/v3/command"):
			writes += 1
			let body = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
			revoked = request.value(forHTTPHeaderField: "X-Api-Key")
			let resetOnly = body == ["name": "ResetApiKey"]
			#expect(resetOnly)
			if failure == .timeout { throw URLError(.timedOut) }
			status = failure == .unauthorized ? 401 : 201
			data = Data(#"{"id":4,"name":"ResetApiKey","status":"queued"}"#.utf8)
		default: throw RadarrError.invalidURL
		}
		return (data, try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
	}
}

@Suite @MainActor struct HostAdminTests {
	private let vault = VaultDouble()

	private func configured(_ transport: HostProbe) async throws -> HostAdministration.Model {
		let session = RadarrSession(installationID: UUID(), store: vault, transport: transport)
		let setup = ConnectionForm.Model(session: session)
		setup.address = "https://server.invalid/movies"
		setup.secret = UUID().uuidString
		await setup.test()
		try #require(setup.save())
		let model = HostAdministration.Model(session: session)
		await model.load()
		return model
	}

	@Test(arguments: [HostProbe.Failure.restart, .certificate, nil] as [HostProbe.Failure?])
	private func changedBaseRequiresExplicitVerification(_ failure: HostProbe.Failure?) async throws {
		let transport = HostProbe(failure)
		let model = try await configured(transport)
		let original = model.session.generation
		model.edit(.urlBase, "/new")
		#expect(model.changes == [.urlBase])
		await model.save()
		#expect((model.problem == .uncertain) == (failure == .restart))
		#expect(await transport.checks == 1)
		#expect(model.session.generation == original)
		let repair = ConnectionForm.Model(session: model.session)
		repair.address = "https://server.invalid/new"
		await repair.test()
		#expect(await transport.checks == 1)
		repair.secret = UUID().uuidString
		await repair.test()
		#expect(repair.save() == (failure == nil))
		#expect((model.session.generation == original) == (failure != nil))
		#expect(await transport.writes == 1)
	}

	@Test func incompleteReplacementAndForeignReservationsDoNotWrite() async throws {
		let transport = HostProbe()
		let model = try await configured(transport)
		let token = UUID()
		model.session.adminWrite = token
		await model.rotate()
		#expect(model.session.adminWrite == token)
		model.session.adminWrite = nil
		model.edit(.urlBase, "/new")
		await transport.omitSchedule()
		await model.save()
		#expect(model.stale)
		#expect(await transport.writes == 0)
	}

	@Test func driftAndProxyCredentialTransferBlockWrites() async throws {
		let transport = HostProbe()
		let model = try await configured(transport)
		model.edit(.proxyHostname, "other.invalid")
		#expect(!model.canSave)
		model.edit(.proxyHostname, "proxy.invalid")
		model.edit(.urlBase, "/new")
		#expect(model.canSave)
		await transport.changePort()
		await model.save()
		#expect(model.problem != nil)
		#expect(await transport.writes == 0)
	}

	@Test(arguments: [HostProbe.Failure.unauthorized, .timeout, nil] as [HostProbe.Failure?])
	private func resetIsNeverReplayedDuringRepair(_ failure: HostProbe.Failure?) async throws {
		let transport = HostProbe(failure)
		let model = try await configured(transport)
		let original = model.session.generation
		let sibling = HostAdministration.Model(session: model.session)
		await sibling.load()
		await model.rotate()
		#expect(model.needsKey)
		#expect((model.problem == .key) == (failure != nil))
		#expect(model.session.adminWrite == nil)
		let repair = ConnectionForm.Model(session: model.session)
		await repair.test()
		#expect(repair.problem == .key)
		#expect(!repair.save())
		repair.secret = UUID().uuidString
		#expect(!repair.save())
		await repair.test()
		vault.locked = true
		#expect(!repair.save())
		#expect(model.session.generation == original)
		await sibling.rotate()
		vault.locked = false
		#expect(repair.save())
		#expect(model.session.generation != original)
		await model.rotate()
		#expect(await transport.writes == 1)
	}
}
