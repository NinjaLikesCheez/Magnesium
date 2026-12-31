import Common
import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

extension ImportInspectionTests {
	private var candidates: String {
		#"""
		[{"path":"/Inbox/A","folderName":"Inbox","size":8,"movie":{"id":4},"indexerFlags":2,
		"quality":{"quality":{"id":7}},"languages":[{"id":1}],"rejections":[{"reason":"No match"}]},
		{"path":"/Inbox/B","size":9,"movie":{"id":4},"quality":{"quality":{"id":7}},"languages":[{"id":1}]},
		{"path":"/Inbox/C","size":5}]
		"""#
	}

	private var checked: String {
		#"""
		[{"path":"/Inbox/B","movieId":5,"movie":{"id":5,"title":"Dusk"},"indexerFlags":0,
		"quality":{"quality":{"id":7,"name":"HD"}},"languages":[{"id":1,"name":"English"}],"rejections":[]},
		{"path":"/Inbox/A","movieId":4,"movie":{"id":4,"title":"Dawn"},"indexerFlags":2,"releaseGroup":"Blue",
		"quality":{"quality":{"id":7,"name":"HD"}},"languages":[{"id":1,"name":"English"}],"rejections":[]}]
		"""#
	}

	private func manual(
		_ replies: [(Int, String)], source: ImportSource = .folder("/Inbox")
	) async throws -> (ManualReview, ImportSpy) {
		let rows = DownloadScan(source)?.downloadClientId == nil ? candidates : tracked(candidates)
		let spy = ImportSpy([
			(200, rows), (200, #"[{"id":4,"title":"Dawn"},{"id":5,"title":"Dusk"}]"#),
			(200, #"[{"quality":{"id":7,"name":"HD"}}]"#), (200, #"[{"id":1,"name":"English"}]"#),
		] + replies)
		let session = try await configured(spy)
		let preview = ImportInspection.Model(session: session, source: source)
		await preview.load()
		let model = try #require(ManualReview(preview))
		await model.load()
		model.edits[0].included = true
		model.edits[1].included = true
		return (model, spy)
	}

	private func tracked(_ rows: String) -> String {
		rows.replacingOccurrences(of: #""path":"#, with: #""downloadId":"one","path":"#)
	}

	#if DEBUG
		@Test func nightFerryCaptureOffersReplacementReview() async throws {
			let session = RadarrSession(installationID: UUID(), store: InMemoryKeychain(), transport: ImportCaptureTransport())
			let editor = ConnectionForm.Model(session: session)
			editor.address = "https://capture.invalid"
			editor.secret = UUID().uuidString
			await editor.test()
			try #require(editor.save())
			let preview = ImportInspection.Model(session: session, source: .folder("/Inbox"))
			await preview.load()
			let model = try #require(ManualReview(preview))
			await model.load()
			model.edits[0].included = true
			model.edits[0].movieId = 5
			await model.reprocess()
			#expect(model.approval?.previous == [5: 51])
		}
	#endif

	@Test(arguments: [RadarrEvent.queue, .movie, .command])
	func activityDuringFinalReprocessRevokesImport(_ change: RadarrEvent) async throws {
		let download = #"{"id":8,"downloadId":"one","status":"completed","outputPath":"/Inbox"}"#
		let item = try JSONDecoder().decode(QueueItem.self, from: Data(download.utf8))
		let queue = #"{"page":1,"pageSize":50,"totalRecords":1,"records":[\#(download)]}"#
		let completed = #"{"name":"MoviesSearch","id":7,"status":"completed","body":{"movieIds":[5]}}"#
		let (model, spy) = try await manual([
			(200, tracked(checked)), (200, existing), (200, "[]"), (200, tracked(candidates)),
			(200, queue), (200, existing), (200, "[]"), (200, tracked(checked)), (201, completed),
		], source: .download(item))
		model.edits[1].movieId = 5
		await model.reprocess()
		let approval = try #require(model.approval)
		let tick = ManualTick()
		await spy.suspendNext("POST manualimport", tick: tick)
		let submission = Task {
			defer { tick.ticks.continuation.finish() }
			await model.confirm(approval)
		}
		let response = try await tick.next()
		if change == .command {
			await model.preview.commands.submit(.moviesSearch([5]))
		} else {
			model.preview.session.recordActivity(change)
		}
		response.resume()
		await submission.value
		#expect(model.problem != nil)
		#expect(model.approval == nil)
		#expect(model.preview.job == nil)
		#expect(await spy.calls.filter { $0 == "POST command" }.count == (change == .command ? 1 : 0))
	}

	@Test func activityDuringCredentialPreventsManualImport() async throws {
		let (model, spy) = try await manual([
			(200, checked), (200, existing), (200, "[]"), (200, candidates),
			(200, existing), (200, "[]"), (200, checked),
		])
		model.edits[1].movieId = 5
		await model.reprocess()
		let approval = try #require(model.approval)
		try await revokeDuringCredential(model.preview.session, event: .movie) { await model.confirm(approval) }
		#expect(model.preview.stale)
		#expect(model.preview.job == nil)
		#expect(await !spy.calls.contains("POST command"))
	}

	@Test func removedQueueEntryCannotAuthorizeImport() async throws {
		let download = #"{"id":8,"downloadId":"one","status":"completed","outputPath":"/Inbox"}"#
		let item = try JSONDecoder().decode(QueueItem.self, from: Data(download.utf8))
		let (model, spy) = try await manual([
			(200, tracked(checked)), (200, "[]"), (200, "[]"), (200, tracked(candidates)),
			(200, #"{"page":1,"pageSize":50,"totalRecords":0,"records":[]}"#),
		], source: .download(item))
		model.edits[1].movieId = 5
		await model.reprocess()
		let review = try #require(model.approval)
		await model.confirm(review)
		#expect(model.approval == nil)
		#expect(await spy.calls.last == "GET queue")
		#expect(await spy.bodies.count == 1)
	}

	@Test func supersededReviewAndWrongReprocessPathCannotAuthorizeImport() async throws {
		let wrong = checked.replacingOccurrences(of: "/Inbox/B", with: "/Inbox/A")
		let (model, spy) = try await manual([
			(200, checked), (200, "[]"), (200, "[]"), (200, checked), (200, "[]"), (200, "[]"), (200, wrong),
		])
		model.edits[1].movieId = 5
		await model.reprocess()
		let stale = try #require(model.approval)
		model.edits[0].releaseGroup = "Blue"
		#expect(model.approval == nil)
		await model.reprocess()
		await model.confirm(stale)
		#expect(model.approval != nil)
		await model.reprocess()
		#expect(model.problem != nil)
		#expect(model.approval == nil)
		#expect(await spy.calls.filter { $0.hasPrefix("POST") } == Array(repeating: "POST manualimport", count: 3))
	}

	@Test func duplicateTargetAndNewRejectionBlockManualImport() async throws {
		let rejected = checked.replacingOccurrences(of: "\"rejections\":[]", with: #""rejections":[{"reason":"Sample"}]"#)
		let (model, spy) = try await manual([(200, rejected)])
		await model.reprocess()
		#expect(model.duplicateMovie)
		#expect(await spy.bodies.isEmpty)
		model.edits[1].movieId = 5
		await model.reprocess()
		#expect(model.results.first?.rejections?.first?.reason == "Sample")
		#expect(model.approval == nil)
		#expect(await spy.calls.suffix(1) == ["POST manualimport"])
		#expect(await spy.bodies.count == 1)
	}

	private var existing: String { #"[{"id":9,"movieId":4,"path":"/Library/Old"}]"# }

	@Test(arguments: [true, false], [ReviewedImport.Mode.copy, .move])
	func destinationCannotReplaceAnotherSelectedSource(atConfirm: Bool, mode: ReviewedImport.Mode) async throws {
		let collision = existing.replacingOccurrences(of: "/Library/Old", with: "/Inbox/B")
		let (model, spy) = try await manual([
			(200, checked), (200, atConfirm ? existing : collision), (200, "[]"),
			(200, candidates), (200, collision), (200, "[]"), (200, checked),
		])
		model.mode = mode
		model.edits[1].movieId = 5
		await model.reprocess()
		if atConfirm {
			let review = try #require(model.approval)
			await model.confirm(review)
		}
		#expect(model.approval == nil)
		#expect(model.problem != nil)
		#expect(await spy.calls.last == "GET moviefile")
		#expect(await spy.calls.contains("POST command") == false)
	}

	@Test func existingTargetChangedAfterReviewInvalidatesApproval() async throws {
		let (model, spy) = try await manual([
			(200, checked), (200, existing), (200, "[]"),
			(200, candidates), (200, #"[{"id":10,"movieId":4,"path":"/Library/Old"}]"#),
		])
		model.edits[1].movieId = 5
		await model.reprocess()
		let approval = try #require(model.approval)
		#expect(approval.previous[4] == 9)
		await model.confirm(approval)
		#expect(model.approval == nil)
		#expect(model.problem != nil)
		#expect(await spy.bodies.count == 1)
	}

	@Test(arguments: ["rejection", "group", "title", "mapped"])
	func changedReprocessingRevokesApproval(change: String) async throws {
		let fresh = switch change {
		case "rejection": checked.replacingOccurrences(of: "[]", with: #"[{"reason":"Sample"}]"#)
		case "group": checked.replacingOccurrences(of: "Blue", with: "Red")
		case "title": checked.replacingOccurrences(of: "Dusk", with: "Night")
		default: checked.replacingOccurrences(of: #""movieId":5"#, with: #""movieId":5,"movieFileId":3"#)
		}
		let (model, spy) = try await manual([
			(200, checked), (200, "[]"), (200, "[]"), (200, candidates), (200, "[]"), (200, "[]"), (200, fresh),
		])
		model.edits[1].movieId = 5
		await model.reprocess()
		let review = try #require(model.approval)
		await model.confirm(review)
		await model.confirm(review)
		#expect(model.approval == nil)
		#expect(model.problem != nil)
		#expect(model.preview.job == nil)
		#expect(await spy.calls.filter { $0.hasPrefix("POST") } == ["POST manualimport", "POST manualimport"])
		let bodies = await spy.bodies
		try #require(bodies.count == 2)
		let original = try #require(try JSONSerialization.jsonObject(with: bodies[0]) as? NSArray)
		let repeated = try JSONSerialization.jsonObject(with: bodies[1]) as? NSArray
		#expect(repeated == original)
	}

	private var receipt: String {
		#"""
		{"name":"ManualImport","id":1,"status":"completed","body":{"importMode":"move","files":[
		{"path":"/Inbox/A","movieId":4,"folderName":"Inbox","indexerFlags":2,"releaseGroup":"Blue",
		"quality":{"quality":{"id":7,"name":"HD"}},"languages":[{"id":1,"name":"English"}]},
		{"path":"/Inbox/B","movieId":5,"indexerFlags":0,
		"quality":{"quality":{"id":7,"name":"HD"}},"languages":[{"id":1,"name":"English"}]}]}}
		"""#
	}

	@Test func failedReplacementDistinguishesMissingPreviousFileFromUnchangedAndUnreadable() async throws {
		let failed = receipt.replacingOccurrences(of: "completed", with: "failed")
		let queue = #"{"page":1,"pageSize":50,"totalRecords":0,"records":[]}"#
		let (model, spy) = try await manual([
			(200, checked), (200, existing), (200, "[]"), (200, candidates), (200, existing), (200, "[]"),
			(200, checked), (201, failed),
			(200, "[]"), (200, "[]"), (200, queue),
			(200, existing), (200, "[]"), (200, queue),
			(500, ""), (200, "[]"), (200, queue),
		])
		model.mode = .move
		model.edits[1].movieId = 5
		await model.reprocess()
		let approval = try #require(model.approval)
		await model.confirm(approval)
		let job = try #require(model.preview.job)
		#expect(job.state == .failed)
		let commands = model.preview.commands
		await commands.checkImport(job)
		#expect(commands.outcomes[job.id]?.files == [4: .missingPrevious, 5: .unresolved])
		await commands.checkImport(job)
		#expect(commands.outcomes[job.id]?.files[4] == .previousPresent)
		await commands.checkImport(job)
		#expect(commands.outcomes[job.id]?.files[4] == .readFailed)
		#expect(await spy.calls.filter { $0 == "POST command" }.count == 1)
	}

	@Test(arguments: [RadarrEvent.movie, .queue])
	func supersededImportReadbackCannotReportMatchingFilesOrQueue(_ event: RadarrEvent) async throws {
		let (model, spy) = try await manual([
			(200, checked), (200, "[]"), (200, "[]"), (200, candidates), (200, "[]"), (200, "[]"),
			(200, checked), (201, receipt), (200, #"[{"id":6,"movieId":4,"size":8}]"#), (200, "[]"),
			(200, #"{"page":1,"pageSize":50,"totalRecords":0,"records":[]}"#),
		])
		model.edits[1].movieId = 5
		model.mode = .move
		await model.reprocess()
		let approval = try #require(model.approval)
		await model.confirm(approval)
		let job = try #require(model.preview.job)
		let tick = ManualTick()
		await spy.suspendNext("GET queue", tick: tick)
		let check = Task {
			defer { tick.ticks.continuation.finish() }
			await model.preview.commands.checkImport(job)
		}
		let response = try await tick.next()
		model.preview.session.recordActivity(event)
		response.resume()
		await check.value
		#expect(model.preview.commands.outcomes[job.id] == nil)
		#expect(await spy.calls.filter { $0 == "POST command" }.count == 1)
	}

	@Test(arguments: [201, 0]) func partialManualImportNeverReplays(status: Int) async throws {
		let (model, spy) = try await manual([
			(200, checked), (200, "[]"), (200, "[]"), (200, candidates), (200, "[]"), (200, "[]"),
			(200, checked), (status, receipt), (200, #"[{"id":6,"movieId":4,"size":8}]"#), (200, "[]"),
			(200, #"{"page":1,"pageSize":50,"totalRecords":0,"records":[]}"#),
		])
		model.edits[1].movieId = 5
		await model.reprocess()
		let stale = try #require(model.approval)
		model.mode = .move
		await model.confirm(stale)
		let approval = try #require(model.approval)
		await model.confirm(approval)
		await model.confirm(approval)
		let job = try #require(model.preview.job)
		#expect(job.state == (status == 201 ? .completed : .submissionUncertain))
		#expect(model.preview.commands.searchJobs.isEmpty)
		await model.preview.commands.checkImport(job)
		#expect(model.preview.commands.outcomes[job.id]?.files == [4: .newMatchingSize, 5: .unresolved])
		#expect(model.preview.commands.outcomes[job.id]?.queueCount == 0)
		let bodies = await spy.bodies
		try #require(bodies.count == 3)
		let command = try #require(try JSONSerialization.jsonObject(with: bodies[2]) as? [String: Any])
		let expected = try #require(try JSONSerialization.jsonObject(with: Data(receipt.utf8)) as? [String: Any])
		#expect(command["name"] as? String == "ManualImport")
		#expect(command["importMode"] as? String == "move")
		let expectedBody = try #require(expected["body"] as? [String: Any])
		let expectedFiles = try #require(expectedBody["files"] as? NSArray)
		#expect(command["files"] as? NSArray == expectedFiles)
		#expect(await spy.calls.filter { $0 == "POST command" }.count == 1)
	}
}
