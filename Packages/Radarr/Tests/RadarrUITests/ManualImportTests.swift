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
		_ replies: [(Int, String)],
		source: ImportSource = .folder("/Inbox"), rowsOverride: String? = nil
	) async throws -> (ManualReview, ImportSpy) {
		let rows = DownloadScan(source)?.downloadClientId == nil ? candidates : tracked(candidates)
		let spy = ImportSpy([
			(200, rowsOverride ?? rows), (200, #"[{"id":4,"title":"Dawn"},{"id":5,"title":"Dusk"}]"#),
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

	private func reviewedDownload(_ replies: [(Int, String)]) async throws -> (ManualReview, ReviewedImport, ImportSpy) {
		let source = #"{"id":8,"downloadId":"one","status":"completed","outputPath":"/Inbox"}"#
		let item = try JSONDecoder().decode(QueueItem.self, from: Data(source.utf8))
		let (model, spy) = try await manual([
			(200, tracked(checked)), (200, "[]"), (200, "[]"),
		] + replies, source: .download(item))
		model.edits[1].movieId = 5
		await model.reprocess()
		return (model, try #require(model.approval), spy)
	}

	private func removalPage(_ sameID: Bool) -> String {
		let id = sameID ? "ONE" : "two"
		let path = sameID ? "/Other" : "/inbox/A/"
		return #"""
		{"page":1,"pageSize":50,"totalRecords":1,"records":[
		{"id":9,"downloadId":"\#(id)","status":"completed","outputPath":"\#(path)"}]}
		"""#
	}

	@Test(arguments: [true, false], [true, false])
	func removalReservesSourceBeforeDispatchAndAfterTimeout(sameID: Bool, credentials: Bool) async throws {
		let page = removalPage(sameID)
		let (model, approval, spy) = try await reviewedDownload([(200, page), (200, page), (0, ""), (200, page)])
		let session = model.preview.session
		let queue = MovieQueue.Model(session: session)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		let folder = try #require(DownloadScan(.folder(sameID ? "/Other/Film" : "/Inbox")))
		let tick = ManualTick()
		if credentials {
			session.mutationCredentialWait = { await tick.wait() }
		} else {
			await spy.suspendNext("DELETE 9", tick: tick)
		}
		let task = Task {
			defer { tick.ticks.continuation.finish() }
			await review.confirm(.remove(.init(client: .delete)), selection: [9])
		}
		let resume = try await tick.next()
		session.mutationCredentialWait = nil
		#expect(model.approval == nil)
		await session.commands.submit(.manualImport(approval))
		await session.commands.submit(.downloadedMoviesScan(folder))
		resume.resume()
		await task.value
		#expect(review.reply == .uncertain)
		await session.commands.submit(.manualImport(approval))
		await session.commands.submit(.downloadedMoviesScan(folder))
		#expect(await spy.calls.filter { $0 == "POST command" || $0 == "DELETE 9" } == ["DELETE 9"])
		let unresolved = try #require(session.commands.uncertainRemovals.first)
		session.commands.acknowledge(unresolved)
		#expect(session.commands.uncertainRemovals.isEmpty)
	}

	@Test func removalReservesSourceBeforeQueuePreflightReturns() async throws {
		let page = removalPage(false)
		let (model, approval, spy) = try await reviewedDownload([(200, page), (200, page), (200, ""), (200, page)])
		let queue = MovieQueue.Model(session: model.preview.session)
		await queue.load()
		let removal = QueueReview(queue: queue, rows: try #require(queue.items))
		let tick = ManualTick()
		await spy.suspendNext("GET queue", tick: tick)
		let task = Task {
			defer { tick.ticks.continuation.finish() }
			await removal.confirm(.remove(.init(client: .delete)), selection: [9])
		}
		let response = try await tick.next()
		await model.preview.commands.submit(.manualImport(approval))
		response.resume()
		await task.value
		#expect(removal.reply == .accepted)
		#expect(await spy.calls.filter { $0 == "POST command" || $0 == "DELETE 9" } == ["DELETE 9"])
	}

	@Test(arguments: ["identity", "path", "unrelated", "priorEvent", "activity"])
	func completedRemovalDuringFinalReprocessOnlyRevokesOverlappingImports(overlap: String) async throws {
		let download = #"{"id":8,"downloadId":"one","status":"completed","outputPath":"/Inbox"}"#
		let sourcePage = #"{"page":1,"pageSize":50,"totalRecords":1,"records":[\#(download)]}"#
		let page = removalPage(overlap != "path").replacingOccurrences(
			of: "ONE", with: overlap == "identity" ? "ONE" : "two")
		let empty = #"{"page":1,"pageSize":50,"totalRecords":0,"records":[]}"#
		let (model, approval, spy) = try await reviewedDownload([
			(200, page), (200, tracked(candidates)), (200, sourcePage), (200, "[]"), (200, "[]"),
			(200, tracked(checked)), (200, page), (200, ""), (200, empty), (0, ""),
		])
		let queue = MovieQueue.Model(session: model.preview.session)
		await queue.load()
		let removal = QueueReview(queue: queue, rows: try #require(queue.items))
		let tick = ManualTick()
		await spy.suspendNext("POST manualimport", tick: tick)
		let submission = Task {
			defer { tick.ticks.continuation.finish() }
			await model.confirm(approval)
		}
		let response = try await tick.next()
		if overlap == "priorEvent" { model.preview.session.recordActivity(.queue) }
		await removal.confirm(.remove(.init(client: .delete)), selection: [9])
		#expect(removal.reply == .accepted)
		#expect(removal.results[9] == .absent)
		#expect(model.preview.commands.uncertainRemovals.isEmpty)
		if overlap == "activity" { model.preview.session.historyChanges.invalidateActivity() }
		response.resume()
		await submission.value
		#expect(model.approval == nil)
		#expect(await spy.calls.filter { $0 == "POST command" }.count == (overlap == "unrelated" ? 1 : 0))
	}

	@Test(arguments: [true, false])
	func acceptedRemovalKeepsReservationUntilVerified(absent: Bool) async throws {
		let page = removalPage(false)
		let empty = #"{"page":1,"pageSize":50,"totalRecords":0,"records":[]}"#
		let (model, approval, spy) = try await reviewedDownload([
			(200, page), (200, page), (200, ""), (200, absent ? empty : page), (0, ""),
		])
		let session = model.preview.session
		let queue = MovieQueue.Model(session: session)
		await queue.load()
		let review = QueueReview(queue: queue, rows: try #require(queue.items))
		await review.confirm(.remove(.init(client: .delete)), selection: [9])
		#expect(review.reply == .accepted)
		await session.commands.submit(.manualImport(approval))
		#expect(await spy.calls.filter { $0 == "POST command" }.count == (absent ? 1 : 0))
	}

	@Test(arguments: ["queued", "started"])
	func folderScanBlocksOnlyOverlappingQueueRemoval(_ state: String) async throws {
		let page = removalPage(false)
		let command = #"{"name":"DownloadedMoviesScan","id":1,"status":"\#(state)","body":{"path":"/Inbox"}}"#
		let siblingCommand = command.replacingOccurrences(of: "/Inbox", with: "/Inbox2")
			.replacingOccurrences(of: #""id":1"#, with: #""id":2"#)
		let spy = ImportSpy([(200, page), (201, command), (201, siblingCommand)])
		let session = try await configured(spy)
		let queue = MovieQueue.Model(session: session)
		await queue.load()
		let rows = try #require(queue.items)
		let target = try #require(DownloadScan(.folder("/Inbox")))
		await session.commands.submit(.downloadedMoviesScan(target))
		let job = try #require(session.commands.scanJob(for: target))
		#expect(job.state == (state == "queued" ? .queued : .running))
		let review = QueueReview(queue: queue, rows: rows)
		await review.confirm(.remove(.init(client: .delete)), selection: [9])
		#expect(await spy.calls == ["GET queue", "POST command"])
		let sibling = try #require(DownloadScan(.folder("/Inbox2")))
		await session.commands.submit(.downloadedMoviesScan(sibling))
		#expect(session.commands.scanJob(for: sibling)?.state == job.state)
		#expect(await spy.calls == ["GET queue", "POST command", "POST command"])
	}

	@Test(arguments: [true, false], [true, false])
	func importReservesSourceThroughCredentialsAndLostReply(sameID: Bool, credentials: Bool) async throws {
		let page = removalPage(sameID)
		let (model, approval, spy) = try await reviewedDownload([(200, page), (0, ""), (200, page), (200, page)])
		let session = model.preview.session
		let queue = MovieQueue.Model(session: session)
		await queue.load()
		let rows = try #require(queue.items)
		let tick = ManualTick()
		if credentials {
			session.mutationCredentialWait = { await tick.wait() }
		} else {
			await spy.suspendNext("POST command", tick: tick)
		}
		let task = Task {
			defer { tick.ticks.continuation.finish() }
			await session.commands.submit(.manualImport(approval))
		}
		let resume = try await tick.next()
		session.mutationCredentialWait = nil
		let action = QueueAction.remove(.init(client: .delete))
		await QueueReview(queue: queue, rows: rows).confirm(action, selection: [9])
		resume.resume()
		await task.value
		#expect(model.preview.job?.state == .submissionUncertain)
		await QueueReview(queue: queue, rows: rows).confirm(action, selection: [9])
		#expect(await spy.calls.filter { $0 == "POST command" || $0 == "DELETE 9" } == ["POST command"])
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

	private var movie: String {
		#"{"id":4,"tmdbId":42,"monitored":true,"movieFileId":9,"path":"/Library"}"#
	}
	private var disk: String {
		#"""
		[{"id":9,"movieId":4,"path":"/Library/Old.mkv","relativePath":"Old.mkv","size":8,"indexerFlags":0,
		"quality":{"quality":{"id":7,"name":"HD"}},"languages":[{"id":1,"name":"English"}]}]
		"""#
	}
	private var renameReads: [(Int, String)] {
		[(200, movie), (200, #"{"folder":"Dawn"}"#), (200, disk),
		 (200, #"[{"movieId":4,"movieFileId":9,"existingPath":"Old.mkv","newPath":"Dawn.mkv"}]"#),
		 (200, #"{"directories":[],"files":[{"path":"/Library/Old.mkv","size":8}]}"#)]
	}

	private func reviewed(_ replies: [(Int, String)]) async throws -> (RadarrSession, ImportSpy, ReviewedImport) {
		let (model, spy) = try await manual([(200, checked), (200, disk), (200, "[]")] + replies)
		model.edits[1].movieId = 5
		model.mode = .move
		await model.reprocess()
		return (model.preview.session, spy, try #require(model.approval))
	}

	@Test(arguments: [4, 6])
	func finalReviewTracksOnlySelectedDiskRevisions(changed: Int) async throws {
		let (model, spy) = try await manual([
			(200, checked), (200, disk), (200, "[]"), (200, candidates), (200, disk), (200, "[]"),
			(200, checked), (201, receipt),
		])
		model.edits[1].movieId = 5
		model.mode = .move
		await model.reprocess()
		let review = try #require(model.approval)
		let gate = ManualTick()
		await spy.suspendNext("POST manualimport", tick: gate)
		let task = Task {
			defer { gate.ticks.continuation.finish() }
			await model.confirm(review)
		}
		let response = try await gate.next()
		model.preview.session.edits.invalidateDisk(changed)
		response.resume()
		await task.value
		#expect(await spy.calls.filter { $0 == "POST command" }.count == (changed == 4 ? 0 : 1))
	}

	@Test(arguments: [201, 0])
	func importLocksEveryMovieUntilTerminalOrAcknowledged(status: Int) async throws {
		let queued = receipt.replacingOccurrences(of: "completed", with: "queued")
		let reads = renameReads + [(200, movie), (200, disk)]
		let (session, spy, review) = try await reviewed(reads + [(status, queued), (200, receipt)])
		let maintenance = MovieMaintenance.Model(session: session, id: 4)
		await maintenance.load()
		let rename = try #require(maintenance.preview?.review)
		let detail = MovieDetail.Model(id: 4, session: session)
		await detail.loadMovie()
		await detail.files.load()
		let files = try #require(MovieFiles.Model(detail: detail))
		files.selection = [9]
		files.reviewDeletion()
		let gate = ManualTick()
		await spy.suspendNext("POST command", tick: gate)
		let task = Task {
			defer { gate.ticks.continuation.finish() }
			await session.commands.submit(.manualImport(review))
		}
		let response = try await gate.next()
		#expect(!maintenance.available)
		#expect(!session.edits.canManageFiles(5))
		let before = await spy.calls
		await session.commands.submit(.renameFile(rename))
		#expect(await spy.calls == before)
		response.resume()
		await task.value
		let job = try #require(session.commands.jobs[.manualImport(review)])
		#expect(job.state == (status == 201 ? .queued : .submissionUncertain))
		#expect(!session.edits.canManageFiles(4) && !session.edits.canManageFiles(5))
		#expect(session.edits.canManageFiles(6))
		await maintenance.submit(.renameFile(rename))
		#expect(await spy.calls == before)
		if status == 201 { await session.commands.reconcile(job) } else { session.commands.dismiss(job) }
		#expect(session.edits.canManageFiles(4) && session.edits.canManageFiles(5))
		#expect(Set(session.edits.diskRevisions.keys) == [4, 5])
		#expect(!maintenance.fresh)
		let calls = await spy.calls
		await files.confirmDeletion()
		#expect(files.problem == .stale)
		#expect(await spy.calls == calls)
	}

	@Test(arguments: [true, false])
	func fileWriterBlocksReviewedCommand(correction: Bool) async throws {
		let (session, spy, review) = try await reviewed([
			(200, movie), (200, disk), (200, #"[{"quality":{"id":7,"name":"HD"}}]"#),
			(200, #"[{"id":1,"name":"English"}]"#), (200, movie), (200, disk), (0, ""), (200, movie), (200, disk),
		])
		let detail = MovieDetail.Model(id: 4, session: session)
		await detail.loadMovie()
		await detail.files.load()
		let files = try #require(MovieFiles.Model(detail: detail))
		await files.loadOptions()
		files.selection = [9]
		files.reviewDeletion()
		if correction {
			files.edit(9)
			files.draft?.edition = "Extended"
		}
		let gate = ManualTick()
		await spy.suspendNext(correction ? "PUT 9" : "DELETE 9", tick: gate)
		let task = Task {
			defer { gate.ticks.continuation.finish() }
			if correction { await files.save() } else { await files.confirmDeletion() }
		}
		let response = try await gate.next()
		await session.commands.submit(.manualImport(review))
		#expect(session.commands.jobs.isEmpty)
		#expect(await !spy.calls.contains("POST command"))
		response.resume()
		await task.value
		#expect(Set(session.edits.diskRevisions.keys) == [4])
	}

	@Test(arguments: [201, 0])
	func renameBlocksReviewedCommand(status: Int) async throws {
		let queued = #"{"id":3,"name":"RenameFiles","body":{"movieId":4,"files":[9]},"status":"queued"}"#
		let (session, spy, review) = try await reviewed(renameReads + renameReads + [(status, queued)])
		let maintenance = MovieMaintenance.Model(session: session, id: 4)
		await maintenance.load()
		let rename = try #require(maintenance.preview?.review)
		let gate = ManualTick()
		await spy.suspendNext("GET filesystem", tick: gate)
		let task = Task {
			defer { gate.ticks.continuation.finish() }
			await maintenance.submit(.renameFile(rename))
		}
		let response = try await gate.next()
		await session.commands.submit(.manualImport(review))
		response.resume()
		await task.value
		#expect(maintenance.job?.state == (status == 201 ? .queued : .submissionUncertain))
		await session.commands.submit(.manualImport(review))
		#expect(session.commands.jobs[.manualImport(review)] == nil)
		#expect(await spy.calls.filter { $0 == "POST command" }.count == 1)
	}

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

extension ImportInspectionTests {
	@Test func aliasedSelectionsCannotEvenReprocess() async throws {
		let rows = candidates.replacingOccurrences(of: "/Inbox/B", with: "/inbox//a")
		let (model, spy) = try await manual([], rowsOverride: rows)
		model.edits[1].movieId = 5
		#expect(!model.canCheck)
		await model.reprocess()
		#expect(model.approval == nil)
		#expect(await spy.calls.allSatisfy { $0.hasPrefix("GET ") })
	}

	@Test(arguments: ["/inbox//b", #"\\Inbox\\B"#, "/Inbox/../B", "/Inbox/B."])
	func replacementCannotAliasSelectedSource(_ path: String) async throws {
		let collision = existing.replacingOccurrences(of: "/Library/Old", with: path)
		let (model, spy) = try await manual([(200, checked), (200, collision), (200, "[]")])
		model.edits[1].movieId = 5
		await model.reprocess()
		#expect(model.approval == nil)
		#expect(model.problem != nil)
		#expect(await spy.calls.suffix(2) == ["POST manualimport", "GET moviefile"])
	}

	@Test(arguments: ["/Library/New", "/library/Café", "/Library/Cafe\u{301}", "/inbox//b"])
	func sameFileIDCannotAuthorizeChangedPath(_ path: String) async throws {
		let first = existing.replacingOccurrences(of: "/Library/Old", with: "/Library/Café")
		let changed = existing.replacingOccurrences(of: "/Library/Old", with: path)
		let (model, spy) = try await manual([
			(200, checked), (200, first), (200, "[]"), (200, candidates), (200, changed), (200, "[]"), (200, checked),
		])
		model.edits[1].movieId = 5
		await model.reprocess()
		let review = try #require(model.approval)
		await model.confirm(review)
		#expect(model.approval == nil)
		#expect(model.problem != nil)
		#expect(await spy.calls.suffix(2) == ["GET manualimport", "GET moviefile"])
		#expect(await !spy.calls.contains("POST command"))
	}

	@Test func activityBeforeReviewBlocksReprocessing() async throws {
		let (model, spy) = try await manual([])
		model.edits[1].movieId = 5
		try #require(model.canCheck)
		model.preview.session.recordActivity(.movie)
		#expect(!model.canCheck)
		await model.reprocess()
		#expect(model.approval == nil)
		#expect(await spy.calls.allSatisfy { $0.hasPrefix("GET ") })
	}

	@Test(arguments: [RadarrEvent.movie, .queue])
	func activityBeforeConfirmRevokesManualApproval(_ event: RadarrEvent) async throws {
		let (model, approval, spy) = try await reviewedDownload([])
		let before = await spy.calls
		model.preview.session.recordActivity(event)
		#expect(!model.current)
		#expect(model.approval == nil)
		#expect(ManualReview(model.preview) == nil)
		await model.confirm(approval)
		await model.reprocess()
		#expect(await spy.calls == before)
		#expect(await !spy.calls.contains("POST command"))
	}
}
