import Common
import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor MaintenanceServer: RadarrTransport {
	enum Scenario { case normal, unchanged, collision, changed, moved, timeout, mismatch, skipped, renamed }
	private var renamed = false
	private var removed = false
	private var deleted = false
	private var loseReply = false
	let scenario: Scenario
	private var previews = 0
	private var folder = "/Movies/Old"
	private(set) var submissions: [Data] = []
	private var command = ""
	private var holdDisk = false
	private var waiting = false
	private(set) var requests = 0

	func moveFolder() { folder = "/Movies/New" }
	func loseDeleteReply() { loseReply = true }
	func pauseDisk() { holdDisk = true }
	func resumeDisk() { holdDisk = false }

	func waitForDisk() async throws {
		let deadline = ContinuousClock.now + .seconds(60)
		while !waiting && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
		try #require(waiting)
	}

	init(_ scenario: Scenario) { self.scenario = scenario }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		requests += 1
		let url = try #require(request.url)
		let movie = #"""
			{"id":7,"title":"Example","tmdbId":42,"movieFileId":9,"hasFile":true,"path":"\#(folder)",
			"monitored":false,"qualityProfileId":1,"minimumAvailability":"released","tags":[]}
			"""#
		let filename = renamed ? "Example.mkv" : "Old.mkv"
		let source = #"{"path":"\#(folder)/\#(filename)","size":500}"#
		let body: String
		var status = 200
		switch (request.httpMethod, url.path) {
		case ("GET", "/api/v3/system/status"): body = #"{"appName":"Radarr","version":"7.1.2.11103"}"#
		case ("GET", "/api/v3/movie/7"): body = movie
		case ("GET", "/api/v3/movie"): body = removed ? "[]" : "[\(movie)]"
		case ("DELETE", "/api/v3/movie/7"), ("DELETE", "/api/v3/moviefile/9"):
			if loseReply { throw URLError(.timedOut) }
			removed = url.lastPathComponent == "7"
			deleted = url.lastPathComponent == "9"
			body = ""
		case ("GET", "/api/v3/qualityprofile"): body = #"[{"id":1,"name":"HD"}]"#
		case ("GET", "/api/v3/tag"): body = "[]"
		case ("GET", "/api/v3/rootfolder"): body = #"[{"id":2,"path":"/Archive","accessible":true}]"#
		case ("GET", "/api/v3/movie/7/folder"): body = #"{"folder":"Example"}"#
		case ("GET", "/api/v3/moviefile"):
			let file = #"{"id":9,"movieId":7,"relativePath":"\#(filename)","path":"\#(folder)/\#(filename)","size":500}"#
			body = deleted ? "[]" : "[\(file)]"
		case ("GET", "/api/v3/rename"):
			#expect(url.query == "movieId=7")
			previews += 1
			let target = scenario == .changed && previews > 1 ? "Other.mkv" : "Example.mkv"
			body = scenario == .unchanged ? "[]" : #"""
				[{"movieId":7,"movieFileId":9,"existingPath":"Old.mkv","newPath":"\#(target)"}]
				"""#
		case ("GET", "/api/v3/filesystem"):
			if holdDisk {
				waiting = true
				defer { waiting = false }
				let deadline = ContinuousClock.now + .seconds(60)
				while holdDisk && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
				try #require(!holdDisk)
			}
			let other = scenario == .collision ? #",{"path":"/Movies/Old/EXAMPLE.mkv"}"# : ""
			body = #"{"directories":[],"files":[\#(source)\#(other)]}"#
		case ("POST", "/api/v3/command"):
			let data = try #require(request.httpBody)
			submissions.append(data)
			if scenario == .timeout { throw URLError(.timedOut) }
			command = try #require(String(data: data, encoding: .utf8))
			let name = try #require((JSONSerialization.jsonObject(with: data) as? [String: Any])?["name"] as? String)
			if scenario == .mismatch { command = #"{"movieId":7,"files":[10]}"# }
			body = #"{"id":3,"name":"\#(name)","body":\#(command),"status":"queued"}"#
			status = 201
		case ("GET", "/api/v3/command/3"):
			renamed = scenario == .renamed
			let state = scenario == .skipped || renamed ? "completed" : "failed"
			body = #"{"id":3,"name":"RenameFiles","body":\#(command),"status":"\#(state)"}"#
		default: Issue.record("Unexpected maintenance request"); throw URLError(.unsupportedURL)
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct MovieMaintenanceTests {
	private func configured(_ server: MaintenanceServer) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: InMemoryKeychain(), transport: server)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://example.invalid"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return session
	}

	@Test(arguments: [CommandRequest.refreshMovie(7), .rescanMovie(7)])
	func scope(_ request: CommandRequest) async throws {
		let server = MaintenanceServer(.normal)
		let session = try await configured(server)
		await session.commands.submit(request)
		let data = try #require(await server.submissions.first)
		let body = try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
		if request == .refreshMovie(7) {
			#expect(body == ["name": "RefreshMovie", "movieIds": [7]] as NSDictionary)
		} else {
			#expect(body == ["name": "RescanMovie", "movieId": 7] as NSDictionary)
		}
		#expect(session.commands.jobs[request]?.state == .queued)
		#expect(!session.edits.reserveFiles(7))
		#expect(session.commands.searchJobs.isEmpty)
	}

	@Test(arguments: [CommandRequest.refreshMovie(7), .rescanMovie(7)], [false, true])
	func maintenanceReservesMovieAndExpiresDisk(_ request: CommandRequest, loseReply: Bool) async throws {
		let server = MaintenanceServer(loseReply ? .timeout : .normal)
		let session = try await configured(server)
		let detail = MovieDetail.Model(id: 7, session: session)
		await detail.loadMovie()
		let removal = try #require(MovieRemoval.Model(detail: detail))
		removal.review()
		try #require(removal.pending != nil)
		let summary = try #require(detail.movie.value?.summary)
		let generation = session.generation
		let context = try await session.withClient {
			try await $0.bulkMovies([7: summary], generation: generation, moving: true)
		}
		var draft = BulkMovieEdit.Draft()
		draft.root = 2
		draft.move = true
		let bulk = try context.review(draft)
		let move = try #require(bulk.entries.first)
		let before = session.edits.diskRevisions[7]
		await session.commands.submit(request)
		#expect(session.commands.jobs[request]?.state == (loseReply ? .submissionUncertain : .queued))
		#expect(session.edits.diskRevisions[7] != before)
		#expect(session.edits.diskRevisions[8] == nil)
		#expect(session.edits.canEdit(8))
		#expect(!session.edits.canEdit(7))
		#expect(!removal.ready)
		let count = await server.requests
		await removal.confirm()
		let saved = await session.edits.submit(move)
		let result = await session.edits.submitBulk(bulk)
		#expect(!saved)
		#expect(!result.submitted)
		#expect(await server.requests == count)
	}

	@Test(arguments: [MaintenanceServer.Scenario.unchanged, .collision, .changed, .moved])
	private func unsafePreviewNeverWrites(_ scenario: MaintenanceServer.Scenario) async throws {
		let server = MaintenanceServer(scenario)
		let session = try await configured(server)
		let model = MovieMaintenance.Model(session: session, id: 7)
		await model.load()
		if scenario == .unchanged || scenario == .collision {
			#expect(model.preview?.review == nil)
			#expect(model.preview?.unchanged == (scenario == .unchanged))
		} else {
			let review = try #require(model.preview?.review)
			if scenario == .moved { await server.moveFolder() }
			await model.submit(.renameFile(review))
			#expect(model.preview == nil)
			#expect(model.job?.state == .rejected(.validation))
			#expect(session.edits.diskRevisions[7] == nil)
		}
		#expect(await server.submissions.isEmpty)
	}

	@Test func renameReservesMovieBeforeDispatchAndWhileQueued() async throws {
		let server = MaintenanceServer(.normal)
		let session = try await configured(server)
		let detail = MovieDetail.Model(id: 7, session: session)
		await detail.loadMovie()
		let removal = try #require(MovieRemoval.Model(detail: detail))
		await detail.files.load()
		let files = try #require(MovieFiles.Model(detail: detail))
		files.selection = [9]
		files.reviewDeletion()
		try #require(files.review != nil)
		removal.review()
		try #require(removal.pending != nil)
		let summary = try #require(detail.movie.value?.summary)
		let generation = session.generation
		let context = try await session.withClient {
			try await $0.bulkMovies([7: summary], generation: generation, moving: true)
		}
		var draft = BulkMovieEdit.Draft()
		draft.root = 2
		draft.move = true
		let bulk = try context.review(draft)
		let move = try #require(bulk.entries.first)
		let model = MovieMaintenance.Model(session: session, id: 7)
		await model.load()
		let review = try #require(model.preview?.review)
		await server.pauseDisk()
		let submission = Task { await model.submit(.renameFile(review)) }
		try await server.waitForDisk()
		#expect(model.job?.state == .submitting)
		#expect(session.edits.canEdit(8))
		#expect(!removal.ready)
		let before = await server.requests
		await files.confirmDeletion()
		#expect(files.problem == .stale)
		await removal.confirm()
		await session.edits.save(7, change: .monitored(true))
		#expect(await server.requests == before)
		await server.resumeDisk()
		await submission.value
		#expect(model.job?.state == .queued)
		let queued = await server.requests
		#expect(!session.edits.reserveFiles(7))
		let saved = await session.edits.submit(move)
		#expect(!saved)
		let result = await session.edits.submitBulk(bulk)
		#expect(!result.submitted)
		#expect(!removal.ready)
		#expect(await server.requests == queued)
		#expect(await server.submissions.count == 1)
	}

	@Test func completedRenameRequiresCurrentDiskEvidence() async throws {
		let server = MaintenanceServer(.renamed)
		let session = try await configured(server)
		let model = MovieMaintenance.Model(session: session, id: 7)
		await model.load()
		let review = try #require(model.preview?.review)
		await model.submit(.renameFile(review))
		let queued = try #require(model.job)
		#expect(queued.state == .queued)
		#expect(!session.edits.canEdit(7))
		await session.commands.reconcile(queued)
		#expect(model.job?.state == .completed)
		#expect(session.edits.canEdit(7))
		#expect(model.location == nil)
		await model.check()
		#expect(model.location == .proposed)
		session.recordActivity(.movie)
		#expect(model.location == nil)
		await server.pauseDisk()
		let check = Task { await model.check() }
		try await server.waitForDisk()
		session.recordActivity(.queue)
		await server.resumeDisk()
		await check.value
		#expect(model.location == nil)
		await model.check()
		#expect(model.location == .proposed)
		#expect(await server.submissions.count == 1)
	}

	@Test(arguments: [false, true], [false, true])
	func localDeletionExpiresCachedAndInFlightEvidence(removeMovie: Bool, loseReply: Bool) async throws {
		let server = MaintenanceServer(.renamed)
		let session = try await configured(server)
		let model = MovieMaintenance.Model(session: session, id: 7)
		await model.load()
		let review = try #require(model.preview?.review)
		await model.submit(.renameFile(review))
		await session.commands.reconcile(try #require(model.job))
		await model.check()
		try #require(model.location == .proposed)
		let detail = MovieDetail.Model(id: 7, session: session)
		await detail.loadMovie()
		await detail.files.load()
		let activity = session.activityRevision
		if loseReply { await server.loseDeleteReply() }
		await server.pauseDisk()
		let check = Task { await model.check() }
		try await server.waitForDisk()
		if removeMovie {
			let removal = try #require(MovieRemoval.Model(detail: detail))
			removal.review()
			await removal.confirm()
			#expect(removal.submitted != nil)
			#expect(removal.uncertain == loseReply)
			removal.dismissResult()
		} else {
			let files = try #require(MovieFiles.Model(detail: detail))
			files.selection = [9]
			files.reviewDeletion()
			await files.confirmDeletion()
			#expect(files.outcomes[9] == (loseReply ? .present : .absent))
		}
		#expect(model.location == nil)
		await server.resumeDisk()
		await check.value
		#expect(session.activityRevision == activity)
		#expect(model.location == nil)
		if loseReply {
			await model.check()
			#expect(model.location == .proposed)
		}
	}

	@Test func localFileChangeDiscardsInFlightRenamePreview() async throws {
		let server = MaintenanceServer(.normal)
		let session = try await configured(server)
		let model = MovieMaintenance.Model(session: session, id: 7)
		let activity = session.activityRevision
		await server.pauseDisk()
		let load = Task { await model.load() }
		try await server.waitForDisk()
		session.edits.reconcileFiles(7, movie: nil, files: nil, deletion: false)
		await server.resumeDisk()
		await load.value

		#expect(session.activityRevision == activity)
		#expect(!model.loading)
		#expect(!model.fresh)
		#expect(model.preview == nil)
		#expect(model.problem == nil)
		await model.load()
		#expect(model.fresh)
		#expect(model.preview?.review != nil)
		#expect(await server.submissions.isEmpty)
	}

	@Test func fileChangesExpireOnlyTheAffectedPreview() async throws {
		let server = MaintenanceServer(.normal)
		let session = try await configured(server)
		let model = MovieMaintenance.Model(session: session, id: 7)
		await model.load()
		let review = try #require(model.preview?.review)
		session.edits.reconcileFiles(8, movie: nil, files: nil, deletion: true)
		#expect(model.fresh)
		session.edits.reconcileFiles(7, movie: nil, files: nil, deletion: false)
		#expect(!model.fresh)
		await model.submit(.renameFile(review))
		#expect(await server.submissions.isEmpty)
	}

	@Test func movieEventExpiresConfirmation() async throws {
		let server = MaintenanceServer(.normal)
		let session = try await configured(server)
		let model = MovieMaintenance.Model(session: session, id: 7)
		await model.load()
		let review = try #require(model.preview?.review)
		session.recordActivity(.movie)
		#expect(!model.fresh)
		await model.submit(.renameFile(review))
		#expect(await server.submissions.isEmpty)
	}

	@Test(arguments: [MaintenanceServer.Scenario.normal, .timeout, .mismatch, .skipped])
	private func reconcileWithoutReplaying(_ scenario: MaintenanceServer.Scenario) async throws {
		let server = MaintenanceServer(scenario)
		let session = try await configured(server)
		let model = MovieMaintenance.Model(session: session, id: 7)
		await model.load()
		let review = try #require(model.preview?.review)
		let request = CommandRequest.renameFile(review)
		await model.submit(request)
		let job = try #require(model.job)
		if scenario == .normal || scenario == .skipped {
			let disk = try #require(session.edits.diskRevisions[7])
			#expect(job.state == .queued)
			let revision = session.commands.refreshID
			await session.commands.reconcile(job)
			#expect(session.edits.diskRevisions[7] != disk)
			#expect(model.job?.state == (scenario == .normal ? .failed : .completed))
			#expect(session.commands.refreshID != revision)
		} else {
			#expect(job.state == .submissionUncertain)
			#expect(session.edits.diskRevisions[7] != nil)
			#expect(!session.edits.canEdit(7))
		}
		await model.check()
		#expect(model.location == .original)
		await model.submit(request)
		let submissions = await server.submissions
		#expect(submissions.count == 1)
		let data = try #require(submissions.first)
		let body = try #require(JSONSerialization.jsonObject(with: data) as? NSDictionary)
		#expect(body == ["name": "RenameFiles", "movieId": 7, "files": [9]] as NSDictionary)
		model.dismiss(try #require(model.job))
		#expect(session.edits.canEdit(7))
	}
}
