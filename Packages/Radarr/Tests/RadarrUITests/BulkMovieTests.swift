import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor BulkTransport: RadarrTransport {
	private(set) var writes: [Data] = []
	private(set) var mutations: [String] = []
	private let importStatus: String

	private var preflight: ManualTick?
	private var removed = false
	private var extraRoot: String?
	private var afterDiskCheck = false
	private(set) var checkedDisk = false

	init(importStatus: String = "queued") { self.importStatus = importStatus }

	private var duringRead: (@MainActor @Sendable () async -> Void)?

	func interceptRead(_ action: @escaping @MainActor @Sendable () async -> Void) {
		duringRead = action
	}

	func pauseNextRead(_ tick: ManualTick) { preflight = tick }

	func addRoot(_ path: String, afterDiskCheck: Bool) {
		extraRoot = path
		self.afterDiskCheck = afterDiskCheck
	}

	func removeMovie() { removed = true }

	private var invalidateRead: (@MainActor @Sendable () -> Void)?

	func onReadback(_ action: @escaping @MainActor @Sendable () -> Void) {
		invalidateRead = action
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if !writes.isEmpty, url.lastPathComponent == "moviefile", let invalidateRead {
			self.invalidateRead = nil
			await invalidateRead()
		}
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		if let method = request.httpMethod, method != "GET" { mutations.append(method) }
		if url.lastPathComponent == "command" {
			if importStatus == "timeout" { throw URLError(.timedOut) }
			let data = try #require(request.httpBody)
			let payload = try #require(String(data: data, encoding: .utf8))
			let reply = #"{"name":"ManualImport","id":7,"status":"\#(importStatus)","body":\#(payload)}"#
			let response = try #require(HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: nil))
			return (Data(reply.utf8), response)
		}
		if request.httpMethod == "GET", let duringRead {
			self.duringRead = nil
			await duringRead()
			throw URLError(.timedOut)
		}
		if request.httpMethod == "GET", let preflight {
			self.preflight = nil
			await preflight.wait()
			throw URLError(.timedOut)
		}
		return try movieResponse(request, url: url)
	}

	private func movieResponse(_ request: URLRequest, url: URL) throws -> (Data, URLResponse) {
		let sent = !writes.isEmpty
		func movie(_ id: Int) -> String {
			let root = sent && id == 1 ? "New" : "Old"
			return """
				{"id":\(id),"tmdbId":\(100 + id),"title":"Film \(id)","monitored":\(id == 2),
				"qualityProfileId":\(id == 2 ? 2 : 1),"minimumAvailability":"released","tags":[\(id)],
				"rootFolderPath":"/\(root)","path":"/\(root)/F\(id)","movieFileId":\(id),"movieFile":\(file(id, root))}
				"""
		}
		func file(_ id: Int, _ root: String) -> String {
			#"{"id":\#(id),"movieId":\#(id),"size":10,"relativePath":"a.mkv","path":"/\#(root)/F\#(id)/a.mkv"}"#
		}
		let body: String
		switch url.lastPathComponent {
		case "movie": body = "[" + (removed ? [1, 3] : [1, 2, 3]).map(movie).joined(separator: ",") + "]"
		case "qualityprofile": body = #"[{"id":1,"name":"HD"},{"id":2,"name":"UHD"}]"#
		case "tag": body = #"[{"id":1,"label":"a"},{"id":2,"label":"b"},{"id":3,"label":"c"}]"#
		case "rootfolder":
			var roots = [#"{"id":1,"path":"/Old","accessible":true}"#, #"{"id":2,"path":"/New","accessible":true}"#]
			if let extraRoot, !afterDiskCheck || checkedDisk {
				roots.append(#"{"id":3,"path":"\#(extraRoot)","accessible":true}"#)
			}
			body = "[" + roots.joined(separator: ",") + "]"
		case "1", "2", "3": body = movie(try #require(Int(url.lastPathComponent)))
		case "folder": body = #"{"folder":"F\#(url.deletingLastPathComponent().lastPathComponent)"}"#
		case "moviefile", "rename":
			let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
			let id = try #require(items?.first(where: { $0.name == "movieId" })?.value.flatMap(Int.init))
			if url.lastPathComponent == "rename" {
				body = #"[{"movieId":\#(id),"movieFileId":\#(id),"existingPath":"a.mkv","newPath":"b.mkv"}]"#
			} else {
				body = "[\(file(id, sent && id == 1 ? "New" : "Old"))]"
			}
		case "filesystem":
			checkedDisk = true
			let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
			let path = try #require(items?.first(where: { $0.name == "path" })?.value)
			if path == "/Old/" || path == "/New/" {
				body = #"{"directories":[{"path":"\#(path)Sibling"}],"files":[]}"#
			} else {
				let files = switch path {
				case "/Old/F1/" where !sent: file(1, "Old")
				case "/New/F1/" where sent: file(1, "New")
				case "/Old/F2/": file(2, "Old")
				case "/Old/F3/": file(3, "Old")
				default: ""
				}
				body = #"{"directories":[],"files":[\#(files)]}"#
			}
		case "editor":
			#expect(request.httpMethod == "PUT")
			writes.append(try #require(request.httpBody))
			throw URLError(.timedOut)
		default: throw URLError(.unsupportedURL)
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@MainActor @Suite struct BulkMovieTests {
	private func library(_ transport: BulkTransport) async throws -> Movies.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		let list = Movies.Model(session: session, defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
		await list.refresh()
		let movies = try #require(list.movies)
		for movie in movies.prefix(2) { list.bulkSelection[movie.id] = movie }
		return list
	}

	private func manualImport(path: String = "/Inbox/B") throws -> CommandRequest {
		let json = #"""
		{"path":"\#(path)","size":12,"movieId":2,"movie":{"id":2},"indexerFlags":0,
		"quality":{"quality":{"id":7,"name":"HD"}},"languages":[{"id":1,"name":"English"}],"rejections":[]}
		"""#
		let row = try JSONDecoder().decode(ImportCandidate.self, from: Data(json.utf8))
		var edit = ImportEdit(row)
		edit.included = true
		let target = try #require(DownloadScan(.folder("/Inbox")))
		let review = try #require(ReviewedImport(
			revision: UUID(), target: target, mode: .move, edits: [edit], rows: [row],
			previous: [2: 2], replacementPaths: ["/movies/2/old.mkv"]))
		return .manualImport(review)
	}

	private func moveReview(_ list: Movies.Model) async throws -> BulkMovieEdit.Review {
		let context = try await list.bulkContext(moving: true)
		var draft = BulkMovieEdit.Draft()
		draft.root = 2
		draft.move = true
		return try context.review(draft)
	}

	@Test(arguments: ["queued", "started", "timeout"], [false, true])
	func pendingImportBlocksReviewedRemovalAndMoves(status: String, deleteFiles: Bool) async throws {
		let server = BulkTransport(importStatus: status)
		let list = try await library(server)
		let removal = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		removal.selection = [2]
		removal.deleteFiles = deleteFiles
		removal.review()
		try #require(removal.pending != nil)
		let bulk = try await moveReview(list)
		let move = try #require(bulk.entries.first { $0.id == 2 })
		let request = try manualImport()
		await list.session.commands.submit(request)
		let job = try #require(list.session.commands.jobs[request])
		let expected: CommandJob.State = switch status {
		case "queued": .queued
		case "started": .running
		default: .submissionUncertain
		}
		try #require(job.state == expected)
		#expect(!removal.ready)
		await removal.confirm()
		#expect(removal.problem == .stale)
		removal.selection = [1, 2]
		#expect(!removal.ready)
		removal.selection = [1]
		#expect(removal.ready)
		#expect(list.edits.canEdit(1))
		#expect(!list.edits.canEdit(2))
		let result = await list.edits.submitBulk(bulk)
		#expect(!result.submitted)
		let saved = await list.edits.submit(move)
		#expect(!saved)
		#expect(list.edits.problems.isEmpty)
		#expect(await server.mutations == ["POST"])
	}

	enum Writer: Sendable { case removal, move, bulkMove }

	@Test(arguments: [Writer.removal, .move, .bulkMove])
	func activeWriterBlocksManualImport(_ writer: Writer) async throws {
		let server = BulkTransport()
		let list = try await library(server)
		let removal = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		removal.selection = [2]
		removal.review()
		let bulk = try await moveReview(list)
		let move = try #require(bulk.entries.first { $0.id == 2 })
		let request = try manualImport()
		let gate = ManualTick()
		await server.pauseNextRead(gate)
		let task = Task {
			defer { gate.ticks.continuation.finish() }
			switch writer {
			case .removal: await removal.confirm()
			case .move: await list.edits.submit(move)
			case .bulkMove: await list.edits.submitBulk(bulk)
			}
		}
		let read = try await gate.next()
		#expect(!list.edits.canManageFiles(2))
		#expect(list.edits.canManageFiles(3))
		await list.session.commands.submit(request)
		#expect(list.session.commands.jobs[request] == nil)
		read.resume()
		await task.value
		#expect(await server.mutations.isEmpty)
	}

	@Test func staleBulkReadbackNeedsFreshCheck() async throws {
		let server = BulkTransport()
		let list = try await library(server)
		let review = try await moveReview(list)
		await server.onReadback { list.session.recordActivity(.movie) }
		let result = await list.edits.submitBulk(review)
		#expect(result.outcomes[1] == .pending)
		#expect(list.edits.locationUnverified(1))
		await list.edits.check(1)
		#expect(result.outcomes[1] == .confirmed)
		#expect(await server.writes.count == 1)
	}

	@Test(arguments: ["/old/F1/a.mkv", "/New/F1/child/a.mkv", "/New/F10/a.mkv"], [false, true])
	func bulkMoveAndOtherMovieImport(path: String, importFirst: Bool) async throws {
		let server = BulkTransport(importStatus: "timeout")
		let list = try await library(server)
		list.bulkSelection[2] = nil
		let review = try await moveReview(list)
		let request = try manualImport(path: path)
		let sibling = path == "/New/F10/a.mkv"
		if importFirst { await list.session.commands.submit(request) }
		await server.onReadback { list.session.recordActivity(.movie) }
		let result = await list.edits.submitBulk(review)
		#expect(result.submitted == (!importFirst || sibling))
		let presented = BulkMovieEditor.accept(result, library: list)
		#expect((presented != nil) == result.submitted)
		#expect(list.bulkSelection.isEmpty == result.submitted)
		if !importFirst { await list.session.commands.submit(request) }
		#expect((list.session.commands.jobs[request] != nil) == (importFirst || sibling))
		#expect(await server.mutations.count == (sibling ? 2 : 1))
	}

	@Test(arguments: ["/OLD/F2/input", "/New/F2", "/Old/F20"])
	func libraryFolderVetoesWholeMove(_ path: String) async throws {
		let server = BulkTransport()
		let list = try await library(server)
		let review = try await moveReview(list)
		list.session.libraryImports[Data(path.utf8)] = 999
		let result = await list.edits.submitBulk(review)
		#expect(result.submitted == (path == "/Old/F20"))
		#expect(await server.writes.count == (path == "/Old/F20" ? 1 : 0))
	}

	@Test(arguments: [false, true], [false, true])
	func recursiveRemovalAndOtherMovieImport(delete: Bool, importFirst: Bool) async throws {
		let server = BulkTransport(importStatus: "timeout")
		let list = try await library(server)
		let removal = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		removal.selection = [1]
		removal.deleteFiles = delete
		removal.review()
		try #require(removal.pending != nil)
		let request = try manualImport(path: "/Old/F1/disc/a.mkv")
		if importFirst {
			await list.session.commands.submit(request)
			#expect(removal.ready == !delete)
			removal.selection = [2]
			#expect(!removal.ready)
			return
		}
		await server.interceptRead {
			#expect(removal.busy)
			await list.session.commands.submit(request)
		}
		await removal.confirm()
		#expect(removal.problem != nil)
		#expect((list.session.commands.jobs[request] == nil) == delete)
		#expect(await server.mutations.count == (delete ? 0 : 1))
	}

	@Test func scopeDoesNotFollowFiltersOrSilentlyShrink() async throws {
		let server = BulkTransport()
		let list = try await library(server)
		let context = try await list.bulkContext()
		list.search = "Film 3"
		var draft = BulkMovieEdit.Draft()
		draft.monitored = false
		let review = try context.review(draft)
		#expect(review.entries.map(\.id) == [2])
		await server.removeMovie()
		await list.edits.submitBulk(review)
		#expect(await server.writes.isEmpty)
		#expect(list.edits.problems[2] != nil)
	}

	@Test func reviewCannotBeSubmittedOnAnotherInstallationWithMatchingIDs() async throws {
		let source = try await library(BulkTransport())
		let other = BulkTransport()
		let destination = try await library(other)
		let context = try await source.bulkContext()
		var draft = BulkMovieEdit.Draft()
		#expect(try context.review(draft).entries.isEmpty)
		draft.profile = 2
		draft.monitored = false
		let review = try context.review(draft)
		await destination.edits.submitBulk(review)
		#expect(await other.writes.isEmpty)
	}

	@Test func replacingWithNoTagsIsAnExplicitClear() async throws {
		let server = BulkTransport()
		let list = try await library(server)
		let context = try await list.bulkContext()
		var draft = BulkMovieEdit.Draft()
		draft.tags = .replace
		draft.profile = 2
		draft.monitored = false
		let review = try context.review(draft)
		await list.edits.submitBulk(review)
		let data = try #require(await server.writes.first)
		let body = try JSONSerialization.jsonObject(with: data) as? NSDictionary
		let expected: NSDictionary = ["movieIds": [1, 2], "applyTags": "replace", "tags": [Int](),
			"qualityProfileId": 2, "monitored": false]
		#expect(body == expected)
	}

	@Test(arguments: BulkMovieEdit.Tags.allCases)
	func sparsePayload(_ mode: BulkMovieEdit.Tags) async throws {
		let server = BulkTransport()
		let list = try await library(server)
		let context = try await list.bulkContext()
		var draft = BulkMovieEdit.Draft()
		draft.tags = mode
		draft.tagIDs = [1, 3]
		draft.availability = .announced
		list.choices.filter = .unmonitored
		list.search = "Film 3"
		let visible = try await list.choices.visible(list.movies ?? [], search: list.search)
		#expect(visible.map(\.id) == [3])
		let review = try context.review(draft)
		await list.edits.submitBulk(review)
		let data = try #require(await server.writes.first)
		let body = try JSONSerialization.jsonObject(with: data) as? NSDictionary
		let expected: NSDictionary = ["movieIds": [1, 2], "applyTags": mode.rawValue, "tags": [1, 3],
			"minimumAvailability": "announced"]
		#expect(body == expected)
		let first: Set<Int> = mode == .remove ? [] : [1, 3]
		let second: Set<Int> = mode == .remove ? [2] : mode == .add ? [1, 2, 3] : [1, 3]
		#expect(review.entries.first?.draft.tags == first)
		#expect(review.entries.last?.draft.tags == second)
	}

	@Test(arguments: ["/old", "//Old"])
	func collisionIsNotAnUnchangedPathInMixedEdits(_ alias: String) async throws {
		let server = BulkTransport()
		let list = try await library(server)
		await server.addRoot(alias, afterDiskCheck: false)
		let context = try await list.bulkContext()
		var draft = BulkMovieEdit.Draft()
		draft.profile = 2
		draft.root = 1
		#expect(try context.review(draft).entries.map(\.id) == [1])
		draft.root = 3
		#expect(throws: RadarrError.validation) { try context.review(draft) }
		#expect(await server.writes.isEmpty)
	}

	@Test(arguments: ["/Old/F1/Nested", "/New/F1/Nested"], [true, false])
	func nestedRootBlocksMoveAtEitherPreflight(_ path: String, _ late: Bool) async throws {
		let server = BulkTransport()
		let list = try await library(server)
		let context = try await list.bulkContext(moving: true)
		var draft = BulkMovieEdit.Draft()
		draft.root = 2
		draft.move = true
		let review = try context.review(draft)
		await server.addRoot(path, afterDiskCheck: late)
		await list.edits.submitBulk(review)
		if late { #expect(await server.checkedDisk) }
		#expect(await server.writes.isEmpty)
		#expect(list.edits.problems[1] == .conflict)
	}

	@Test(arguments: [true, false]) func bulkPathChangeExpiresOnlySelectedEvidence(_ move: Bool) async throws {
		let server = BulkTransport()
		let list = try await library(server)
		let context = try await list.bulkContext(moving: move)
		var draft = BulkMovieEdit.Draft()
		draft.root = 2
		draft.move = move
		let review = try context.review(draft)
		let selected = MovieMaintenance.Model(session: list.session, id: 1)
		let unrelated = MovieMaintenance.Model(session: list.session, id: 3)
		await selected.load()
		await unrelated.load()
		try #require(selected.fresh && selected.preview?.review != nil)
		let original = try #require(unrelated.preview?.review)
		try #require(unrelated.fresh)

		let result = await list.edits.submitBulk(review)
		#expect(result.submitted)
		#expect(Set(list.edits.diskRevisions.keys) == [1, 2])
		#expect(!selected.fresh)
		#expect(unrelated.fresh)
		#expect(unrelated.preview?.review == original)
		#expect(await server.writes.count == 1)
	}

	@Test(arguments: [true, false]) func partialMoveIsCheckedWithoutReplay(_ move: Bool) async throws {
		let server = BulkTransport()
		let list = try await library(server)
		let context = try await list.bulkContext(moving: move)
		var draft = BulkMovieEdit.Draft()
		draft.root = 2
		draft.move = move
		let review = try context.review(draft)
		let result = await list.edits.submitBulk(review)
		#expect(result.submitted)
		#expect(result.outcomes[1] == (move ? .confirmed : .locationUnverified))
		#expect(list.edits.locationUnverified(1) == !move)
		#expect(result.outcomes[2] == .pending)
		#expect(list.edits.pending[1] == nil)
		#expect(list.edits.pending[2] != nil)
		await list.edits.check(2)
		#expect(list.edits.pending[2] != nil)
		list.edits.stopChecking(2)
		await list.edits.check(2)
		#expect(list.edits.problems[2] == nil)
		#expect(result.outcomes[2] == .stopped)
		#expect(list.edits.locationUnverified(2))
		await list.edits.check(1)
		#expect(list.edits.locationUnverified(1) == !move)
		#expect(await server.writes.count == 1)
		let data = try #require(await server.writes.first)
		let body = try JSONSerialization.jsonObject(with: data) as? NSDictionary
		#expect(body == ["movieIds": [1, 2], "rootFolderPath": "/New", "moveFiles": move] as NSDictionary)
	}
}
