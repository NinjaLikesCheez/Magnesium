import Common
import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

actor ImportSpy: RadarrTransport {
	private var replies: [(Int, String)]
	private(set) var calls: [String] = []
	private(set) var bodies: [Data] = []
	private(set) var queries: [[URLQueryItem]] = []
	private var pause: (route: String, tick: ManualTick)?

	func suspendNext(_ route: String, tick: ManualTick) { pause = (route, tick) }

	init(_ replies: [(Int, String)]) { self.replies = replies }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		calls.append("\(request.httpMethod ?? "") \(url.lastPathComponent)")
		queries.append(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
		if let body = request.httpBody { bodies.append(body) }
		try #require(!replies.isEmpty)
		let (code, body) = replies.removeFirst()
		if let pause, calls.last == pause.route {
			self.pause = nil
			await pause.tick.wait()
		}
		if code == 0 { throw URLError(.timedOut) }
		let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@MainActor func revokeDuringCredential(
	_ session: RadarrSession, event: RadarrEvent, submit: @escaping @MainActor () async -> Void
) async throws {
	let tick = ManualTick()
	session.mutationCredentialWait = { await tick.wait() }
	defer { session.mutationCredentialWait = nil }
	let task = Task {
		defer { tick.ticks.continuation.finish() }
		await submit()
	}
	let credential = try await tick.next()
	session.recordActivity(event)
	credential.resume()
	await task.value
}

@Suite @MainActor struct ImportInspectionTests {
	private let rejected = #"""
	[{"id":9,"path":"/A+B & C/Film.mkv","relativePath":"Film.mkv","movie":{"id":4,"title":"Harbor"},
	"quality":{"quality":{"name":"HD"}},"languages":[{"name":"French"}],"rejections":[{"reason":"Sample"}]}]
	"""#

	func configured(_ spy: ImportSpy) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: InMemoryKeychain(), transport: spy)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return session
	}

	private let download = #"{"id":8,"downloadId":"abc","status":"completed","outputPath":"/Inbox"}"#

	private func queue(_ row: String) -> String {
		#"{"page":1,"pageSize":50,"totalRecords":1,"records":[\#(row)]}"#
	}

	@Test(arguments: [true, false])
	func scanWarnsAboutRecursiveDeletionBeforeSubmitting(fromQueue: Bool) async throws {
		let spy = ImportSpy([(200, "[]")])
		let session = try await configured(spy)
		let item = try JSONDecoder().decode(QueueItem.self, from: Data(download.utf8))
		let source: ImportSource = fromQueue ? .download(item) : .folder("/A+B & C")
		let model = ImportInspection.Model(session: session, source: source)
		await model.load()
		let scan = try #require(model.scan)
		let message = scan.message
		#expect(message.contains(fromQueue ? "/Inbox" : "/A+B & C"))
		#expect(message.contains("copy, move or replace files"))
		#expect(message.contains("Preview filters do not limit this scan"))
		#expect(message.contains("After a successful import, Radarr may recursively delete the source directory"))
		#expect(message.contains("all remaining files, including non-video files"))
		#expect(await spy.calls == ["GET manualimport"])
	}

	@Test func blankScopeNeverReachesTransport() async throws {
		let spy = ImportSpy([])
		let session = try await configured(spy)
		let model = ImportInspection.Model(session: session, source: .folder("  "))
		await model.load()
		#expect(model.problem != nil)
		#expect(model.scan == nil)
		#expect(await spy.calls.isEmpty)
	}

	@Test func oldConfirmationCannotSurviveRefreshOrConnectionChange() async throws {
		let spy = ImportSpy([(200, rejected), (200, rejected)])
		let session = try await configured(spy)
		let model = ImportInspection.Model(session: session, source: .folder("/Inbox"))
		await model.load()
		let old = try #require(model.scan)
		await model.load()
		await model.confirm(old)
		let fresh = try #require(model.scan)
		let editor = ConnectionForm.Model(session: session)
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		await model.confirm(fresh)
		#expect(model.scan == nil)
		#expect(await spy.calls == ["GET manualimport", "GET manualimport"])
	}

	@Test func unsuccessfulScanRequiresFreshInspectionEvenAfterDismissal() async throws {
		let command = #"""
		{"name":"DownloadedMoviesScan","id":1,"status":"completed","result":"unsuccessful","body":{"path":"/Inbox"}}
		"""#
		let spy = ImportSpy([(200, rejected), (201, command)])
		let session = try await configured(spy)
		let model = ImportInspection.Model(session: session, source: .folder("/Inbox"))
		await model.load()
		let scan = try #require(model.scan)
		await model.confirm(scan)
		let job = try #require(model.job)
		#expect(job.state == .failed)
		session.commands.dismiss(job)
		await model.confirm(scan)
		#expect(model.scan == nil)
		#expect(await spy.calls == ["GET manualimport", "POST command"])
	}

	@Test func unfinishedDownloadCanOnlyInspectByDownloadID() async throws {
		let spy = ImportSpy([(200, "[]")])
		let session = try await configured(spy)
		let data = Data(download.replacingOccurrences(of: "completed", with: "downloading").utf8)
		let item = try JSONDecoder().decode(QueueItem.self, from: data)
		let model = ImportInspection.Model(session: session, source: .download(item))
		await model.load()
		#expect(model.items?.isEmpty == true)
		#expect(model.scan == nil)
		#expect(await spy.queries == [[
			URLQueryItem(name: "downloadId", value: "abc"), URLQueryItem(name: "filterExistingFiles", value: "true"),
		]])
		#expect(await spy.calls == ["GET manualimport"])
	}

	@Test(arguments: [true, false])
	func activityDuringCredentialPreventsScan(fromQueue: Bool) async throws {
		let spy = ImportSpy([(200, "[]"), (200, queue(download))])
		let session = try await configured(spy)
		let item = try JSONDecoder().decode(QueueItem.self, from: Data(download.utf8))
		let source: ImportSource = fromQueue ? .download(item) : .folder("/Inbox")
		let model = ImportInspection.Model(session: session, source: source)
		await model.load()
		let approval = try #require(model.scan)
		try await revokeDuringCredential(session, event: .queue) { await model.confirm(approval) }
		#expect(model.stale)
		#expect(model.job == nil)
		#expect(await spy.calls == (fromQueue ? ["GET manualimport", "GET queue"] : ["GET manualimport"]))
	}

	@Test func queueEventDuringTargetCheckPreventsScan() async throws {
		let item = try JSONDecoder().decode(QueueItem.self, from: Data(download.utf8))
		let spy = ImportSpy([(200, "[]"), (200, queue(download))])
		let session = try await configured(spy)
		let model = ImportInspection.Model(session: session, source: .download(item))
		await model.load()
		let scan = try #require(model.scan)
		let tick = ManualTick()
		await spy.suspendNext("GET queue", tick: tick)
		let submission = Task {
			defer { tick.ticks.continuation.finish() }
			await model.confirm(scan)
		}
		let response = try await tick.next()
		session.recordActivity(.queue)
		response.resume()
		await submission.value
		#expect(model.stale && model.job == nil)
		#expect(await spy.calls == ["GET manualimport", "GET queue"])
	}

	@Test func changedQueueTargetPreventsScan() async throws {
		let changed = download.replacingOccurrences(of: "/Inbox", with: "/Elsewhere")
		let spy = ImportSpy([(200, rejected), (200, queue(changed))])
		let session = try await configured(spy)
		let item = try JSONDecoder().decode(QueueItem.self, from: Data(download.utf8))
		let model = ImportInspection.Model(session: session, source: .download(item))
		await model.load()
		let scan = try #require(model.scan)
		await model.confirm(scan)
		#expect(model.stale)
		#expect(await spy.calls == ["GET manualimport", "GET queue"])
	}

	@Test func interruptedDownloadScanIsNotReplayed() async throws {
		let spy = ImportSpy([(200, rejected), (200, queue(download)), (0, ""), (200, "[]")])
		let session = try await configured(spy)
		let item = try JSONDecoder().decode(QueueItem.self, from: Data(download.utf8))
		let model = ImportInspection.Model(session: session, source: .download(item))
		await model.load()
		let scan = try #require(model.scan)
		await model.confirm(scan)
		await model.confirm(scan)
		let job = try #require(model.job)
		#expect(job.state == .submissionUncertain)
		#expect(session.commands.searchJobs.isEmpty)
		await model.load()
		#expect(model.scan == nil)
		let body = try #require(await spy.bodies.first)
		let payload = try JSONDecoder().decode([String: String].self, from: body)
		#expect(payload == [
			"name": "DownloadedMoviesScan", "path": "/Inbox", "downloadClientId": "abc", "importMode": "auto",
		])
		#expect(await spy.calls == ["GET manualimport", "GET queue", "POST command", "GET manualimport"])
	}

	@Test func folderScanTracksOnlyItsOwnPath() async throws {
		let command = #"{"name":"DownloadedMoviesScan","id":1,"status":"queued","body":{"path":"/Inbox"}}"#
		let wrong = command.replacingOccurrences(of: "/Inbox", with: "/Other")
		let spy = ImportSpy([(200, rejected), (201, command), (200, wrong)])
		let session = try await configured(spy)
		let model = ImportInspection.Model(session: session, source: .folder("/Inbox"))
		await model.load()
		let scan = try #require(model.scan)
		await model.confirm(scan)
		let job = try #require(model.job)
		#expect(job.state == .queued)
		await session.commands.reconcile(job)
		#expect(model.job?.state == .unavailable)
		let body = try #require(await spy.bodies.first)
		let payload = try JSONDecoder().decode([String: String].self, from: body)
		#expect(payload == ["name": "DownloadedMoviesScan", "path": "/Inbox", "importMode": "auto"])
		#expect(await spy.calls == ["GET manualimport", "POST command", "GET 1"])
	}

	@Test func folderPreviewAndFilterNeverWrite() async throws {
		let spy = ImportSpy([(200, "[]"), (200, rejected), (405, "")])
		let session = try await configured(spy)
		let model = ImportInspection.Model(session: session, source: .folder("/A+B & C"))
		await model.load()
		#expect(model.items?.isEmpty == true)
		model.filterExistingFiles = false
		#expect(model.items == nil)
		await model.load()
		let row = try #require(model.items?.first)
		#expect(row.relativePath == "Film.mkv")
		#expect(row.movie?.title == "Harbor")
		#expect(row.quality?.quality?.name == "HD")
		#expect(row.languages?.first?.name == "French")
		#expect(row.rejections?.first?.reason == "Sample")
		await model.load()
		#expect(model.stale && model.items?.count == 1)
		#expect(model.problem == .unsupported)
		#expect(await spy.calls == Array(repeating: "GET manualimport", count: 3))
		let queries = await spy.queries
		#expect(queries.map { $0.map(\.name) } == Array(repeating: ["folder", "filterExistingFiles"], count: 3))
		#expect(queries.map { $0.first?.value } == Array(repeating: "/A+B & C", count: 3))
		#expect(queries.map { $0.last?.value } == ["true", "false", "false"])
	}
}
