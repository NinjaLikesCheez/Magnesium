import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

@Suite @MainActor struct AdministrationSyncTests {
	private actor Sender: RadarrTransport {
		var writes = 0
		var checks = 0
		var onPost: (@MainActor @Sendable () -> Void)?
		let lost: Bool
		let name: String
		var complete = false

		init(_ name: String, lost: Bool) {
			self.name = name
			self.lost = lost
		}

		func leaveOnPost(_ leave: @escaping @MainActor @Sendable () -> Void) { onPost = leave }
		func finish() { complete = true }

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			let url = try #require(request.url)
			if url.lastPathComponent == "status" { return try await Probe().send(request) }
			var status = 200
			var body = "[]"
			if request.httpMethod == "POST" {
				writes += 1
				#expect(url.lastPathComponent == "command")
				let payload = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
				#expect(payload == ["name": name])
				await onPost?()
				onPost = nil
				if lost { throw URLError(.timedOut) }
				status = 201
				body = #"{"id":42,"name":"\#(name)","status":"queued"}"#
			} else if url.path.hasSuffix("/command/42") {
				checks += 1
				guard complete else { throw URLError(.timedOut) }
				body = #"{"id":42,"name":"\#(name)","status":"completed"}"#
			} else if url.path.hasSuffix("/config/importlist") {
				body = #"{"id":1,"listSyncLevel":"disabled"}"#
			} else if url.lastPathComponent == "importlist" {
				body = #"""
					[{"id":1,"name":"Example","enabled":true,"implementation":"Example",
					"configContract":"ExampleSettings","fields":[]}]
					"""#
			}
			return (Data(body.utf8), try #require(HTTPURLResponse(url: url, statusCode: status,
				httpVersion: nil, headerFields: nil)))
		}
	}

	private func connected(_ sender: Sender) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: sender)
		let form = ConnectionForm.Model(session: session)
		form.address = "https://server.invalid/movies"
		form.secret = UUID().uuidString
		await form.test()
		try #require(form.save())
		return session
	}

	@Test(arguments: [true, false]) func rssSurvivesNavigation(lost: Bool) async throws {
		let sender = Sender("RssSync", lost: lost)
		let session = try await connected(sender)
		let first = ProviderManagement.Model(session: session, kind: .indexer)
		await first.load()
		first.prepare(.sync)
		await sender.leaveOnPost {
			#expect(first.rss.submitting)
			#expect(first.rss.acknowledgement == nil)
			first.invalidate()
		}
		await first.confirm()
		let next = ProviderManagement.Model(session: session, kind: .indexer)
		await next.load()
		#expect(!next.allowed(.sync))
		next.prepare(.sync)
		await next.confirm()
		#expect(session.administrationSync.lists.available)
		try await resolve(session.administrationSync.rss, sender, session, lost: lost)
		#expect(next.allowed(.sync))
	}

	@Test(arguments: [true, false]) func fullListSurvivesNavigation(lost: Bool) async throws {
		let sender = Sender("ImportListSync", lost: lost)
		let session = try await connected(sender)
		let (settings, rows) = try await session.withClient { client in
			try await (client.serviceSettings(.importlist), client.services(.importlist))
		}
		let track = session.administrationSync.lists
		let first = ListAndMetadata.Model(session: session)
		let reviewed = track.revision
		await sender.leaveOnPost {
			#expect(track.submitting)
			#expect(track.acknowledgement == nil)
			first.leave()
		}
		await first.syncLists(original: settings, lists: rows, reviewed: reviewed)
		let next = ListAndMetadata.Model(session: session)
		#expect(!next.canChange(.importlist))
		#expect(next.canChange(.metadata))
		await next.syncLists(original: settings, lists: rows, reviewed: track.revision)
		try await resolve(track, sender, session, lost: lost)
		#expect(next.canChange(.importlist))
		await next.syncLists(original: settings, lists: rows, reviewed: reviewed)
		#expect(await sender.writes == 1)
	}

	@Test func leavingBeforeDispatchDoesNotReserveOrSend() async throws {
		let sender = Sender("ImportListSync", lost: false)
		let session = try await connected(sender)
		let (settings, rows) = try await session.withClient { client in
			try await (client.serviceSettings(.importlist), client.services(.importlist))
		}
		let lists = ListAndMetadata.Model(session: session)
		defer { session.mutationCredentialWait = nil }
		session.mutationCredentialWait = { await lists.leave() }
		await lists.syncLists(original: settings, lists: rows, reviewed: lists.listSync.revision)
		#expect(!lists.current)
		#expect(lists.listSync.available)
		let provider = ProviderManagement.Model(session: session, kind: .indexer)
		await provider.load()
		provider.prepare(.sync)
		try #require(provider.review != nil)
		session.mutationCredentialWait = { await provider.invalidate() }
		await provider.confirm()
		#expect(provider.rss.available)
		#expect(await sender.writes == 0)
	}

	private func resolve<Job: AdministrationCommand>(
		_ track: AdministrationSync.Track<Job>, _ sender: Sender, _ session: RadarrSession, lost: Bool
	) async throws {
		#expect(!track.available)
		if lost {
			let id = try #require(track.acknowledgement)
			track.acknowledge(UUID())
			#expect(!track.available)
			track.acknowledge(id)
			#expect(await sender.checks == 0)
		} else {
			#expect(track.command?.id == 42)
			#expect(track.acknowledgement == nil)
			let other = Sender("Other", lost: false)
			let otherSession = try await connected(other)
			let before = track.revision
			await track.check(otherSession)
			#expect(await other.checks == 0)
			#expect(track.revision == before)
			await track.check(session)
			#expect(track.statusUnknown)
			#expect(!track.available)
			let stale = try #require(track.acknowledgement)
			await sender.finish()
			await track.check(session)
			track.acknowledge(stale)
			#expect(track.command?.active == false)
			#expect(await sender.checks == 2)
		}
		#expect(track.available)
		#expect(await sender.writes == 1)
	}
}
