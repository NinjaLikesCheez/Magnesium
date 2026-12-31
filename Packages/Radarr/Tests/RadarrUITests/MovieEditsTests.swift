import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor EditTransport: RadarrTransport {
	enum Mode { case success, conflict, rejected, lost, suspended, wrongMovie, downloaded }
	let mode: Mode
	private var event: (@MainActor @Sendable () -> Void)?
	private var eventAt = 0

	func inject(at operation: Int, _ action: @escaping @MainActor @Sendable () -> Void) {
		eventAt = operation
		event = action
	}
	let started = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
	private(set) var operations: [String] = []
	private var movie = #"{"id":9,"monitored":true,"status":"announced","minimumAvailability":"released","#
		+ #""isAvailable":false,"movieFileId":0}"#

	init(_ mode: Mode) {
		self.mode = mode
		if mode == .downloaded {
			movie = #"{"id":9,"monitored":true,"movieFileId":31,"movieFile":{"movieId":9,"#
				+ #""relativePath":"Original.mkv","#
				+ #""customFormats":[{"name":"HDR"}],"customFormatScore":75}}"#
		}
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		operations.append(url.lastPathComponent)
		if eventAt == 6, operations.count == 5 { throw URLError(.timedOut) }
		if operations.count == eventAt, let event {
			self.event = nil
			await event()
		}
		var status = 200
		let body: String
		switch url.lastPathComponent {
		case "movie": body = "[\(movie)]"
		case "9":
			if mode == .downloaded, operations.contains("editor") { throw URLError(.timedOut) }
			if mode != .downloaded, operations.count == 3 {
				// Another user changed monitoring after the initial list and detail reads.
				movie = movie.replacingOccurrences(of: "true", with: "false")
				if mode == .conflict { movie = movie.replacingOccurrences(of: "released", with: "inCinemas") }
			}
			body = movie
		case "editor":
			#expect(request.httpMethod == "PUT")
			let payload = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? NSDictionary
			if mode == .downloaded {
				#expect(payload == ["movieIds": [9], "monitored": false] as NSDictionary)
				body = #"[{"id":9,"monitored":false,"movieFileId":31,"movieFile":{"movieId":9,"#
					+ #""relativePath":"Renamed.mkv","#
					+ #""customFormats":[],"customFormatScore":0}}]"#
				break
			}
			#expect(payload == ["movieIds": [9], "minimumAvailability": "announced"] as NSDictionary)
			if mode == .suspended, operations.count == 4 {
				await withCheckedContinuation { started.continuation.yield($0) }
			}
			if mode == .rejected {
				status = 400
				body = "private validation details"
			} else if mode == .wrongMovie {
				body = #"[{"id":99,"minimumAvailability":"announced"}]"#
			} else {
				movie = movie.replacingOccurrences(of: "released", with: "announced")
					.replacingOccurrences(of: #""isAvailable":false"#, with: #""isAvailable":true"#)
				if mode == .lost { throw URLError(.timedOut) }
				body = "[\(movie)]"
			}
		default: throw RadarrError.invalidURL
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@MainActor @Suite struct MovieEditsTests {
	private let change = MovieMonitoringChange.availability(from: .released, to: .announced)

	private func screens(_ transport: EditTransport) async throws -> (Movies.Model, MovieDetail.Model) {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
		let list = Movies.Model(session: session, defaults: defaults)
		await list.refresh()
		list.selected = 9
		let detail = MovieDetail.Model(id: 9, session: session)
		await detail.loadMovie()
		return (list, detail)
	}

	@Test(arguments: [false, true])
	func monitoringAuthorizationAtCredentials(_ invalidate: Bool) async throws {
		let transport = EditTransport(.success)
		let (list, _) = try await screens(transport)
		let session = list.session
		session.mutationCredentialWait = { [weak session] in
			if invalidate { await session?.recordActivity(.movie) }
		}
		defer { session.mutationCredentialWait = nil }
		await list.edits.save(9, change: change)
		let writes = await transport.operations.filter { $0 == "editor" }
		#expect(writes.count == (invalidate ? 0 : 1))
		#expect(list.edits.saving.isEmpty)
	}

	@Test(arguments: [3, 4, 5, 6])
	func monitoringNeedsStableReadAfterDispatch(_ scenario: Int) async throws {
		// Exercise both a lost PUT and a successful PUT, then automatic and explicit GETs.
		let eventAt = max(4, scenario)
		let server = EditTransport(scenario == 4 ? .success : .lost)
		let (list, detail) = try await screens(server)
		let revision = list.revision
		await server.inject(at: eventAt) { list.session.recordActivity(.movie) }
		await list.edits.save(9, change: change)
		if eventAt == 6 { await list.edits.check(9) }
		#expect(list.edits.problems[9] == .uncertain)
		#expect(list.edits.saving.isEmpty)
		#expect(list.revision == revision)
		#expect(detail.movie.value?.summary.minimumAvailability == "released")
		let before = await server.operations
		await list.edits.save(9, change: change)
		#expect(await server.operations == before)
		await list.edits.check(9)
		#expect(list.edits.problems[9] == nil)
		#expect(detail.movie.value?.summary.minimumAvailability == "announced")
		#expect(await server.operations.filter { $0 == "editor" }.count == 1)
	}

	@Test func liveRefreshDuringSaveDoesNotOverwriteTheEdit() async throws {
		let transport = EditTransport(.suspended)
		let (list, detail) = try await screens(transport)
		let save = Task {
			await list.edits.save(9, change: change)
			transport.started.continuation.finish()
		}
		var iterator = transport.started.stream.makeAsyncIterator()
		let held = try #require(await iterator.next())
		#expect(list.liveRefreshBlocked)
		#expect(detail.liveRefreshBlocked)
		await list.refreshVisible()
		await detail.refreshVisible()
		#expect(await transport.operations == ["movie", "9", "9", "editor"])
		held.resume()
		await save.value
		#expect(!list.liveRefreshBlocked)
		#expect(!detail.liveRefreshBlocked)
		#expect(list.selected == 9)
		#expect(list.movies?.first?.monitored == false)
		#expect(detail.movie.value?.summary.monitored == false)
	}

	@Test func unmonitorKeepsSameFileRenameAndCalculatedFormatsWhenRefreshFails() async throws {
		let transport = EditTransport(.downloaded)
		let (list, detail) = try await screens(transport)
		await list.edits.save(9, change: .monitored(false))
		#expect(list.edits.problems[9] == nil)
		#expect(detail.fileSnapshot.rows?.first?.customFormatScore == 75)

		await detail.edits.check(9)
		#expect(list.edits.problems[9] == .unavailable)
		#expect(list.movies?.first?.monitored == false)
		#expect(detail.movie.value?.summary.monitored == false)
		let file = try #require(detail.fileSnapshot.rows?.first)
		#expect(file.relativePath == "Renamed.mkv")
		#expect(file.customFormats?.first?.name == "HDR")
		#expect(file.customFormatScore == 75)
		#expect(await transport.operations == ["movie", "9", "9", "editor", "9"])
	}

	@Test(arguments: [EditTransport.Mode.success, .lost])
	fileprivate func futureMovieUsesServerAvailabilityWithoutReplaying(_ mode: EditTransport.Mode) async throws {
		let transport = EditTransport(mode)
		let (list, detail) = try await screens(transport)
		let revision = list.revision
		await detail.edits.save(9, change: change)
		#expect(list.edits.problems[9] == nil)
		#expect(list.revision != revision)
		#expect(list.selected == 9)
		for summary in [list.movies?.first, detail.movie.value?.summary] {
			#expect(summary?.monitored == false)
			#expect(summary?.minimumAvailability == "announced")
			#expect(summary?.releaseStatus == "Announced")
			#expect(summary?.filePresent == false)
			#expect(summary?.isAvailable == true)
		}
		let expected = ["movie", "9", "9", "editor"] + (mode == .lost ? ["9"] : [])
		#expect(await transport.operations == expected)
	}

	@Test(arguments: [EditTransport.Mode.rejected, .conflict, .wrongMovie])
	fileprivate func rejectedOrConcurrentChangeReconcilesWithoutPopping(_ mode: EditTransport.Mode) async throws {
		let transport = EditTransport(mode)
		let (list, detail) = try await screens(transport)
		await list.edits.save(9, change: change)
		#expect(list.selected == 9)
		let expected: MovieEdits.Problem = switch mode {
		case .conflict: .conflict
		case .wrongMovie: .uncertain
		default: .rejected
		}
		#expect(list.edits.problems[9] == expected)
		#expect(list.movies?.first?.monitored == false)
		#expect(detail.movie.value?.summary.minimumAvailability == (mode == .conflict ? "inCinemas" : "released"))
		#expect(await transport.operations.filter { $0 == "editor" }.count == (mode == .conflict ? 0 : 1))
		await detail.edits.check(9)
		#expect(list.edits.problems[9] == nil)
		#expect(await transport.operations.last == "9")
	}

	@Test func switchDuringSaveDiscardsLateReplyAndBlocksDuplicate() async throws {
		let replacement = EditTransport(.success)
		let (other, otherDetail) = try await screens(replacement)
		let transport = EditTransport(.suspended)
		let (list, detail) = try await screens(transport)
		let task = Task {
			await list.edits.save(9, change: change)
			transport.started.continuation.finish()
		}
		var iterator = transport.started.stream.makeAsyncIterator()
		let reply = try #require(await iterator.next())
		await detail.edits.save(9, change: change)
		#expect(other.edits.saving.isEmpty)
		#expect(ConnectionForm.Model(session: list.session).forget())
		reply.resume()
		await task.value
		#expect(other.movies?.first?.monitored == true)
		#expect(otherDetail.movie.value?.summary.minimumAvailability == "released")
		#expect(await replacement.operations == ["movie", "9"])
		#expect(list.movies?.first?.minimumAvailability == "released")
		#expect(detail.movie.value?.summary.monitored == true)
		#expect(list.session.edits !== list.edits)
		#expect(list.session.edits.problems.isEmpty)
		#expect(await transport.operations == ["movie", "9", "9", "editor"])
	}
}
