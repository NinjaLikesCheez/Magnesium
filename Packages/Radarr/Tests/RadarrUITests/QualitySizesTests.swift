import Foundation
import RadarrAPI
import SwiftUI
import Testing

@testable import RadarrUI

private actor SizeServer: RadarrTransport, RadarrEventTransport {
	let connection = AsyncStream.makeStream(of: Void.self)
	let gate = AsyncStream.makeStream(of: Void.self)
	private(set) var reads = 0
	var gated = false
	func pauseReads() { gated = true }
	func listen(_ request: URLRequest, receive: @Sendable (RadarrEvent) async -> Void) async throws {
		for await _ in connection.stream { break }
	}

	let version: String
	var minimum = 0.125
	var maximum = "100"
	var cap = 2000
	var loseReply = false
	var contradict = false
	var resetScope = #"{"resetTitles":false}"#
	var applied: [QualityDefinition] = []
	private(set) var payload: Data?
	func contradictReadback() { contradict = true }
	func legacyMaximum() { maximum = "0" }
	func setScope(_ scope: String) { resetScope = scope }
	private(set) var writes: [String] = []

	init(_ version: String = "7.1.2.11103") { self.version = version }
	func changeLimits() { cap = 500 }
	func timeout() { loseReply = true }
	var rows: String {
		#"""
		[{"id":9,"title":"HD","weight":6,"quality":{"id":4,"name":"HDTV","resolution":720,"source":"tv","modifier":"none"},
		"minSize":\#(minimum),"preferredSize":90.5,"maxSize":\#(maximum)},
		{"id":1,"title":"Unknown","weight":1,"quality":{"id":0,"name":"Unknown"},"minSize":0,"maxSize":null}]
		"""#
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe(version: version).send(request) }
		let route = (request.httpMethod ?? "") + " " + url.path
		if request.httpMethod != "GET" { writes.append(route) }
		var status = 200
		let body: String
		switch route {
		case "GET /movies/api/v3/qualitydefinition":
			reads += 1
			if gated { for await _ in gate.stream { break } }
			let original = try JSONDecoder().decode([QualityDefinition].self, from: Data(rows.utf8))
			let current = original.map { row in applied.first { $0.id == row.id } ?? row }
			body = try #require(String(data: try JSONEncoder().encode(current), encoding: .utf8))
		case "GET /movies/api/v3/qualitydefinition/limits": body = #"{"min":0,"max":\#(cap)}"#
		case "PUT /movies/api/v3/qualitydefinition/update":
			let data = try #require(request.httpBody)
			payload = data
			let updates = try JSONDecoder().decode([QualityDefinition].self, from: data)
			if !contradict { applied = updates }
			body = rows // The server can return a cached list.
			if loseReply { throw URLError(.timedOut) }
			status = version.hasPrefix("6.") ? 202 : 200
		case "POST /movies/api/v3/command":
			let data = try #require(request.httpBody)
			let payload = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
			#expect(payload["name"] as? String == "ResetQualityDefinitions")
			#expect(payload["resetTitles"] as? Bool == false)
			#expect(payload.keys.sorted() == ["name", "resetTitles"])
			if loseReply { throw URLError(.timedOut) }
			status = 201
			body = #"{"id":17,"name":"ResetQualityDefinitions","status":"queued","body":\#(resetScope)}"#
		case "GET /movies/api/v3/command/17":
			minimum = 3.75
			body = #"{"id":17,"name":"ResetQualityDefinitions","status":"completed","body":{"resetTitles":false}}"#
		default: Issue.record("Unexpected size route"); throw URLError(.unsupportedURL)
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct QualitySizesTests {
	@Test func delayedRowSetterCannotRestoreDiscardedSizes() async throws {
		let server = SizeServer()
		let session = try await load(server)
		let model = session.qualitySizes
		let row = try #require(model.snapshot?.rows.first { $0.id == 9 })
		let review = model.review
		let old = model.draftBinding(for: row, review: review)
		let clean = model.drafts
		old.minimum.wrappedValue = "2"
		try #require(model.canSave)

		await model.refresh()
		try #require(model.review != review && model.editable && model.drafts == clean)
		old.minimum.wrappedValue = "3"
		#expect(model.drafts == clean)
		#expect(!model.dirty && !model.canSave)
		await model.save()
		#expect(await server.writes.isEmpty)

		let fresh = model.draftBinding(for: row, review: model.review)
		fresh.minimum.wrappedValue = "4"
		#expect(model.drafts[9]?.minimum == "4" && model.canSave)
	}

	private func load(_ transport: SizeServer, clock: UpdateClock = UpdateClock()) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport,
			updateSleep: { try await clock.sleep($0) })
		let setup = ConnectionForm.Model(session: session)
		setup.address = "https://server.invalid/movies"
		setup.secret = UUID().uuidString
		await setup.test()
		try #require(setup.save())
		session.qualitySizes.waitForCache = {}
		await session.qualitySizes.refresh()
		return session
	}

	private func eventually(_ condition: @MainActor () async -> Bool) async throws {
		let deadline = ContinuousClock.now + .seconds(3)
		while !(await condition()) {
			try #require(ContinuousClock.now < deadline)
			await Task.yield()
		}
	}

	@Test(arguments: [30, 120], ["unchanged", "limits", "row"])
	func fallbackRevalidatesDraft(seconds: Int, change: String) async throws {
		let changed = change != "unchanged"
		let server = SizeServer()
		let clock = UpdateClock()
		let session = try await load(server, clock: clock)
		let model = session.qualitySizes
		model.drafts[9]?.maximum = ""
		let draft = model.drafts
		let original = model.snapshot
		try #require(model.canSave)
		await server.pauseReads()
		if change == "limits" { await server.changeLimits() }
		if change == "row" { await server.legacyMaximum() }
		let reader = Task {
			await session.updates.watch(.qualitySizes, busy: { model.busy }, refresh: { await model.refreshVisible() })
		}
		defer { reader.cancel(); server.gate.continuation.finish(); server.connection.continuation.finish() }
		if seconds == 30 { server.connection.continuation.finish() }
		let interval = Duration.seconds(seconds)
		try await eventually { clock.alarms[interval] != nil }
		clock.advance(interval)
		try await eventually { await server.reads == 2 }
		#expect(model.stale && !model.canSave)
		await model.save()
		#expect(await server.writes.isEmpty)
		server.gate.continuation.finish()
		try await eventually { !model.busy }
		#expect(model.drafts == draft && model.snapshot == original)
		#expect(model.canSave == !changed)
		#expect(model.problem == (changed ? .changed : nil))
		await model.save()
		#expect(await server.writes.count == (changed ? 0 : 1))
	}

	@Test(arguments: ["6.4.4.10685", "7.1.2.11103"])
	func fractionalBatch(_ version: String) async throws {
		let server = SizeServer(version)
		let session = try await load(server)
		let model = session.qualitySizes
		model.drafts[9]?.minimum = "90.501"
		#expect(!model.canSave)
		model.drafts[9]?.minimum = "90.5"
		model.drafts[9]?.maximum = "2000.01"
		#expect(!model.canSave)
		model.drafts[9]?.maximum = "2000"
		#expect(model.canSave)
		model.drafts[9]?.minimum = "2.375"
		model.drafts[1]?.preferred = "42.625"
		model.drafts[1]?.maximum = "73.25"
		model.drafts[9]?.maximum = ""
		await model.save()
		let data = try #require(await server.payload)
		let updates = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
		#expect(updates.compactMap { $0["id"] as? Int } == [1, 9])
		let row = try #require(updates.last)
		#expect(row["title"] as? String == "HD" && row["maxSize"] is NSNull)
		#expect(row["preferredSize"] as? Double == 90.5 && row["minSize"] as? Double == 2.375)
		#expect(updates.first?["preferredSize"] as? Double == 42.625)
		#expect(updates.first?["maxSize"] as? Double == 73.25)
		#expect(await server.reads == 3)
		#expect(model.snapshot?.rows.first?.preferredSize == 42.625)
		#expect(model.snapshot?.rows.first?.maxSize == 73.25)
		#expect(model.snapshot?.rows.last?.minSize == 2.375)
		#expect(model.problem == nil && !model.canSave)
		#expect(model.drafts[9]?.maximum == "")
		#expect(await server.writes == ["PUT /movies/api/v3/qualitydefinition/update"])
	}

	@Test func unlimitedPreferredAndLegacyZeroMaximum() async throws {
		let server = SizeServer()
		await server.legacyMaximum()
		let session = try await load(server)
		let model = session.qualitySizes
		#expect(model.drafts[9]?.maximum == "" && !model.dirty)
		model.drafts[9]?.maximum = "0"
		await model.save()
		#expect(await server.writes.isEmpty)
		model.drafts[9]?.maximum = ""
		model.drafts[9]?.preferred = ""
		await model.save()
		let data = try #require(await server.payload)
		let updates = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
		#expect(updates.count == 1)
		let row = try #require(updates.first)
		#expect(row["id"] as? Int == 9 && row["preferredSize"] is NSNull && row["maxSize"] is NSNull)
		let fresh = try #require(model.snapshot?.rows.last)
		#expect(fresh.preferredSize == nil && fresh.maxSize == nil && model.problem == nil)
		#expect(QualitySizes.preferredExample(fresh.preferredSize, minutes: 120) == "Unlimited (prefer larger)")
	}

	@Test func contradictoryReadbackStaysUncertainWithoutReplay() async throws {
		let server = SizeServer()
		let session = try await load(server)
		await server.contradictReadback()
		let model = session.qualitySizes
		model.drafts[9]?.maximum = ""
		await model.save()
		#expect(model.problem == .uncertain && model.snapshot?.rows.last?.maxSize == 100)
		await model.refreshVisible()
		await model.save()
		#expect(model.problem == .uncertain && !model.canReset && !model.canSave)
		#expect(await server.writes.count == 1)
	}

	@Test func timeoutReconcilesWithoutReplay() async throws {
		let server = SizeServer()
		let session = try await load(server)
		await server.timeout()
		let model = session.qualitySizes
		model.drafts[9]?.maximum = ""
		await model.save()
		await model.save()
		#expect(model.problem == nil && !model.canSave)
		#expect(await server.writes.count == 1)
	}

	@Test func staleLimitsAndEventsBlockWrites() async throws {
		let server = SizeServer()
		let session = try await load(server)
		let model = session.qualitySizes
		await server.changeLimits()
		await model.reset(review: model.review)
		#expect(model.problem != nil)
		await model.refresh()
		model.drafts[9]?.maximum = ""
		session.mutationCredentialWait = { [weak session] in await session?.recordActivity(.qualityDefinition) }
		await model.save()
		#expect(model.problem != nil)
		#expect(await server.writes.isEmpty)
	}

	@Test func resetReadsChangedDefaultsOnlyOnItsInstallation() async throws {
		let server = SizeServer()
		let session = try await load(server)
		let other = try await load(SizeServer())
		let model = session.qualitySizes
		let review = model.review
		await model.reset(review: review)
		await model.reset(review: review)
		let job = try #require(model.job)
		#expect(job.state == .queued && session.commands.searchJobs.isEmpty)
		await session.commands.reconcile(job)
		await model.refresh()
		#expect(model.drafts[9]?.minimum == "3.75")
		#expect(other.qualitySizes.drafts[9]?.minimum == "0.125")
		#expect(await server.writes == ["POST /movies/api/v3/command"])
	}

	@Test(arguments: ["{}", #"{"resetTitles":true}"#, "timeout"])
	func unconfirmedResetDoesNotReplay(_ scope: String) async throws {
		let server = SizeServer()
		let session = try await load(server)
		if scope == "timeout" { await server.timeout() } else { await server.setScope(scope) }
		let model = session.qualitySizes
		let token = model.review
		await model.reset(review: token)
		let job = try #require(model.job)
		#expect(job.state == .submissionUncertain && !model.canReset)
		await model.refreshVisible()
		await model.reset(review: model.review)
		#expect(model.job?.state == .submissionUncertain)
		session.commands.dismiss(job)
		await model.reset(review: token)
		#expect(await server.writes == ["POST /movies/api/v3/command"])
	}

	@Test func resetRequiresCurrentConfirmationThroughDispatch() async throws {
		let server = SizeServer()
		let session = try await load(server)
		let model = session.qualitySizes
		let original = model.review
		await model.refresh()
		await model.reset(review: original)
		await session.commands.submit(.resetQualityDefinitions)
		session.mutationCredentialWait = { [weak session] in await session?.recordActivity(.qualityDefinition) }
		await model.reset(review: model.review)
		#expect(model.problem == .changed)
		#expect(model.job == nil)
		#expect(await server.writes.isEmpty)
	}

	@Test func connectionReplacementRetiresDraft() async throws {
		let server = SizeServer()
		let session = try await load(server)
		let old = session.qualitySizes
		old.drafts[9]?.maximum = ""
		#expect(old.canSave)
		old.waitForCache = { await session.invalidateForRemoval(removed: true) }
		await old.save()
		#expect(!old.canSave)
		#expect(await server.writes.isEmpty)
	}
}
