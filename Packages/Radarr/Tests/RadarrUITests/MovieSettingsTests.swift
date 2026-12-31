import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor SettingsServer: RadarrTransport {
	enum Listing { case normal, empty, denied, wrongParent, copied, missingFile }
	let source: String
	let folder: String
	let listing: Listing
	private(set) var lookups: [String] = []
	var collision = false
	var reverted = false
	var finished = false
	var loseReply = false
	private(set) var writes = 0
	private(set) var fileReads = 0
	private(set) var flag: String?
	private var path: String

	init(source: String = "/Films/Harbor", folder: String = "Harbor", listing: Listing = .normal) {
		self.source = source
		self.folder = folder
		self.listing = listing
		path = source
	}
	private var policy = #""qualityProfileId":1,"minimumAvailability":"released","tags":[3]"#

	func collide() { collision = true }
	func changeTags() { policy = #""qualityProfileId":1,"minimumAvailability":"released","tags":[]"# }
	func lose() { loseReply = true }
	func finish(success: Bool) {
		finished = success
		reverted = !success
		if reverted { path = source }
	}

	private var file: String {
		let prefix = path.hasSuffix("/") ? path : path + "/"
		return #"{"id":11,"movieId":7,"relativePath":"film.mkv","size":500,"path":"\#(prefix)film.mkv"}"#
	}
	private var movie: String {
		"""
		{"id":7,"tmdbId":42,"monitored":false,"path":"\(path)",\(policy),"movieFileId":11,
		"movieFile":\(file),"addOptions":{"addMethod":"list","searchForMovie":false}}
		"""
	}

	private var invalidateRead: (@MainActor @Sendable () -> Void)?

	func onReadback(_ action: @escaping @MainActor @Sendable () -> Void) {
		invalidateRead = action
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if writes > 0, url.lastPathComponent == "moviefile", let invalidateRead {
			self.invalidateRead = nil
			await invalidateRead()
		}
		if url.lastPathComponent == "command", let body = request.httpBody,
			String(data: body, encoding: .utf8)?.contains("DownloadedMoviesScan") == true {
			throw URLError(.timedOut)
		}
		if url.lastPathComponent == "status" { return try await Probe(basePath: "").send(request) }
		return try response(request, url: url)
	}

	private func response(_ request: URLRequest, url: URL) throws -> (Data, URLResponse) {
		let body: String
		var status = 200
		switch (request.httpMethod, url.lastPathComponent) {
		case ("GET", "7"): body = movie
		case ("POST", "command"): throw URLError(.timedOut)
		case ("GET", "folder"): body = #"{"folder":"\#(folder)"}"#
		case ("GET", "movie"): body = "[\(movie)]"
		case ("GET", "moviefile"):
			fileReads += 1
			body = "[\(file)]"
		case ("GET", "qualityprofile"): body = #"[{"id":1,"name":"HD"},{"id":2,"name":"UHD"}]"#
		case ("GET", "tag"): body = #"[{"id":3,"label":"old"},{"id":4,"label":"new"}]"#
		case ("GET", "rootfolder"):
			body = #"[{"id":5,"path":"/Films","accessible":true},{"id":6,"path":"/Archive/","accessible":true}]"#
		case ("GET", "filesystem"):
			let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
			#expect(query.contains(URLQueryItem(name: "includeFiles", value: "true")))
			let directory = try #require(query.first { $0.name == "path" }?.value)
			lookups.append(directory)
			let old = source.hasSuffix("/") ? source : source + "/"
			let new = "/Archive/\(folder)/"
			let retained = !finished || listing == .copied
			switch directory {
			case "/Films/", "/Archive/":
				if (listing == .denied && directory == "/Films/") || listing == .empty {
					// UnauthorizedAccessException and an empty folder have identical HTTP 200 results.
					body = #"{"parent":"/","directories":[],"files":[]}"#
					break
				}
				let films = directory == "/Films/"
				let other = listing == .wrongParent ? "/Other/" : directory
				var entries = [#"{"path":"\#(other)Neighbor/"}"#]
				if films ? retained : collision || finished {
					entries.append(#"{"path":"\#(films ? old : new)"}"#)
				}
				body = #"{"parent":"/","directories":[\#(entries.joined(separator: ","))],"files":[]}"#
			case old, new:
				let exists = directory == old ? retained : (finished || collision) && listing != .missingFile
				let disk = #"{"path":"\#(directory)film.mkv","size":500}"#
				body = #"{"directories":[],"files":[\#(exists ? disk : "")]}"#
			default: throw URLError(.unsupportedURL)
			}
		case ("PUT", "7"):
			writes += 1
			status = 202
			flag = url.query
			let json = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? NSDictionary
			#expect(json?["monitored"] as? Bool == false)
			#expect(json?["id"] as? Int == 7)
			#expect((json?["addOptions"] as? NSDictionary)?["addMethod"] as? String == "list")
			#expect(json?["qualityProfileId"] as? Int == 2)
			#expect(json?["tags"] as? [Int] == [4])
			#expect(json?["minimumAvailability"] as? String == "announced")
			path = try #require(json?["path"] as? String)
			policy = #""qualityProfileId":2,"minimumAvailability":"announced","tags":[4]"#
			if loseReply { throw URLError(.timedOut) }
			body = movie
		default: throw URLError(.unsupportedURL)
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct MovieSettingsTests {
	private func setup(_ server: SettingsServer, root: Int = 6, move: Bool = false) async throws
		-> (MovieDetail.Model, MovieSettings.Review) {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: server)
		let form = ConnectionForm.Model(session: session)
		form.address = "https://server.invalid"
		form.secret = UUID().uuidString
		await form.test()
		try #require(form.save())
		let detail = MovieDetail.Model(id: 7, session: session)
		await detail.loadMovie()
		let settings = try await session.withClient { try await $0.movieSettings(7) }
		var draft = settings.draft
		draft.profile = 2
		draft.tags = [4]
		draft.availability = .announced
		draft.root = root
		draft.move = move
		let review = try #require(settings.review(draft))
		return (detail, review)
	}

	@Test(arguments: [false, true]) func moveExpiresDiskEvidenceWithoutActivity(_ loseReply: Bool) async throws {
		let server = SettingsServer()
		let (detail, move) = try await setup(server, move: true)
		let session = try #require(detail.edits.session)
		let activity = session.activityRevision
		if loseReply { await server.lose() }
		await detail.edits.submit(move)
		try #require(await server.writes == 1)
		#expect(Set(session.edits.diskRevisions.keys) == [7])
		await server.finish(success: true)
		await detail.edits.check(7)
		#expect(detail.edits.pending[7] == nil)
		#expect(session.activityRevision == activity)
		#expect(Set(session.edits.diskRevisions.keys) == [7])
	}

	private func manualImport() throws -> CommandRequest {
		let json = #"""
		{"path":"/Inbox/B","size":12,"movieId":7,"movie":{"id":7},"indexerFlags":0,
		"quality":{"quality":{"id":7,"name":"HD"}},"languages":[{"id":1,"name":"English"}],"rejections":[]}
		"""#
		let row = try JSONDecoder().decode(ImportCandidate.self, from: Data(json.utf8))
		var edit = ImportEdit(row)
		edit.included = true
		let target = try #require(DownloadScan(.folder("/Inbox")))
		let review = try #require(ReviewedImport(
			revision: UUID(), target: target, mode: .move, edits: [edit], rows: [row], previous: [7: 11]))
		return .manualImport(review)
	}

	@Test func lostImportReplyBlocksOpenMoveUntilAcknowledged() async throws {
		let server = SettingsServer()
		let (detail, move) = try await setup(server, move: true)
		let session = try #require(detail.edits.session)
		let request = try manualImport()
		await session.commands.submit(request)
		let job = try #require(session.commands.jobs[request])
		try #require(job.state == .submissionUncertain)
		let saved = await detail.edits.submit(move)
		#expect(!saved)
		#expect(await server.writes == 0)
		session.commands.dismiss(job)
		#expect(detail.edits.canEdit(7))
	}

	@Test func moveAwaitingCredentialsBlocksReviewedImport() async throws {
		let server = SettingsServer()
		let (detail, move) = try await setup(server, move: true)
		let session = try #require(detail.edits.session)
		let request = try manualImport()
		let gate = ManualTick()
		session.mutationCredentialWait = { await gate.wait() }
		let task = Task {
			defer { gate.ticks.continuation.finish() }
			await detail.edits.submit(move)
		}
		let credential = try await gate.next()
		session.mutationCredentialWait = nil
		await session.commands.submit(request)
		#expect(session.commands.jobs[request] == nil)
		credential.resume()
		for await subsequent in gate.ticks.stream { subsequent.resume() }
		await task.value
		#expect(await server.writes == 1)
	}

	@Test func unchangedPathSuppressesMoveEvenWithStaleToggle() async throws {
		let server = SettingsServer()
		let (detail, review) = try await setup(server, root: 5, move: true)
		#expect(!review.draft.move)
		#expect(review.original.review(review.original.draft) == nil)
		await detail.edits.submit(review)
		#expect(await server.flag == "moveFiles=false")
	}

	@Test(arguments: [5, 6]) func pathOnlyNeverMoves(_ root: Int) async throws {
		let server = SettingsServer()
		let (detail, review) = try await setup(server, root: root)
		#expect(review.path == (root == 5 ? "/Films/Harbor" : "/Archive/Harbor"))
		await server.lose()
		await detail.edits.submit(review)
		#expect(await server.flag == "moveFiles=false")
		#expect(await server.writes == 1)
		#expect(detail.edits.pending[7] == nil)
		#expect(detail.movie.value?.summary.qualityProfileId == 2)
		#expect(detail.fileSnapshot.present == (root == 5 ? true : nil))
	}

	@Test func pathOnlyMasksCachedAndRefreshedDiskClaimsAcrossScreens() async throws {
		let (detail, review) = try await setup(SettingsServer())
		let cached = try #require(detail.movie.value?.summary)
		let data = Data(#"{"id":1,"tmdbId":99,"movies":[{"tmdbId":42,"isExcluded":false,"status":"released"}]}"#.utf8)
		let item = try JSONDecoder().decode(MovieCollection.self, from: data)
		let edits = detail.edits
		#expect(cached.wantedFile(edits: edits) == "On disk")
		await edits.submit(review)
		await detail.loadMovie()
		let refreshed = try #require(detail.movie.value?.summary)
		for movie in [cached, refreshed] {
			#expect(movie.filePresent == true)
			#expect(movie.wantedFile(edits: edits) == "Location unverified")
			let snapshot = CollectionSnapshot(items: [item], library: [42: movie])
			let rows = snapshot.rows(item, unverifiedMovieIDs: edits.unverifiedMovieIDs)
			#expect(rows.first?.state == .unverified)
			#expect(rows.first?.eligible == false)
		}
	}

	@Test func pathOnlyDatabaseEchoCannotVerifyDiskEvenAfterReload() async throws {
		let server = SettingsServer()
		let (detail, review) = try await setup(server)
		await detail.edits.submit(review)
		#expect(detail.edits.pending[7] == nil)
		#expect(detail.edits.problems[7] == nil)
		#expect(detail.movie.value?.metadata.path == "/Archive/Harbor")
		#expect(detail.fileSnapshot.present == nil)
		#expect(detail.fileSnapshot.rows == nil)
		await detail.loadMovie()
		await detail.files.load()
		#expect(detail.files.value?.first?.path == "/Archive/Harbor/film.mkv")
		#expect(detail.fileSnapshot.present == nil)
		#expect(detail.fileSnapshot.rows == nil)
		#expect(await server.writes == 1)
		#expect(await server.flag == "moveFiles=false")
	}

	@Test(arguments: [false, true])
	func moveReadbackMustStillBeCurrent(_ disk: Bool) async throws {
		let server = SettingsServer()
		let (detail, move) = try await setup(server, move: true)
		let edits = detail.edits
		await edits.submit(move)
		try #require(edits.pending[7] != nil)
		await server.finish(success: true)
		await server.onReadback {
			if disk { edits.invalidateDisk(7) } else { edits.session?.recordActivity(.movie) }
		}
		await edits.check(7)
		#expect(edits.pending[7] != nil)
		#expect(edits.locationUnverified(7))
		await edits.check(7)
		#expect(edits.pending[7] == nil)
		#expect(await server.writes == 1)
	}

	@Test(arguments: ["/Films/Harbor/in", "/archive", "/Archive/Harbor2"], [false, true])
	func scanAndMoveRespectSubtrees(path: String, scanFirst: Bool) async throws {
		let server = SettingsServer()
		let (detail, move) = try await setup(server, move: true)
		let session = try #require(detail.edits.session)
		let scan = try #require(DownloadScan(.folder(path)))
		let request = CommandRequest.downloadedMoviesScan(scan)
		let sibling = path == "/Archive/Harbor2"
		if scanFirst { await session.commands.submit(request) }
		await detail.edits.submit(move)
		if !scanFirst { await session.commands.submit(request) }
		#expect((session.commands.jobs[request] != nil) == (scanFirst || sibling))
		#expect(await server.writes == (scanFirst && !sibling ? 0 : 1))
	}

	@Test(arguments: ["Cache", "rEcOvErY", "@eaDir", ".Trashes"])
	func filteredDestinationCannotAuthorizeMove(_ folder: String) async throws {
		let server = SettingsServer(folder: folder)
		let (detail, review) = try await setup(server, move: true)
		await detail.edits.submit(review)
		#expect(await server.writes == 0)
		#expect(detail.edits.problems[7] == .conflict)
	}

	@Test(arguments: [SettingsServer.Listing.empty, .wrongParent], [true, false])
	fileprivate func ambiguousParentBlocksWrite(_ listing: SettingsServer.Listing, move: Bool) async throws {
		let server = SettingsServer(listing: listing)
		let (detail, review) = try await setup(server, move: move)
		await detail.edits.submit(review)
		#expect(await server.writes == 0)
		#expect(detail.edits.problems[7] == .conflict)
	}

	@Test func filteredSourceCannotAuthorizeMove() async throws {
		let server = SettingsServer(source: "/Films/Cache/")
		let (detail, review) = try await setup(server, move: true)
		await detail.edits.submit(review)
		#expect(await server.writes == 0)
		#expect(detail.edits.problems[7] == .conflict)
	}

	@Test(arguments: [SettingsServer.Listing.copied, .denied])
	fileprivate func trailingSeparatorStillRequiresSourceAbsence(_ listing: SettingsServer.Listing) async throws {
		let server = SettingsServer(source: "/Films/Harbor/", listing: listing)
		let (detail, review) = try await setup(server, move: true)
		await detail.edits.submit(review)
		await server.finish(success: true)
		await detail.edits.check(7)
		#expect(await server.writes == 1)
		#expect(await server.lookups.contains("/Films/"))
		#expect(detail.edits.problems[7] == .moving)
		#expect(detail.fileSnapshot.rows?.first?.path == "/Films/Harbor/film.mkv")
	}

	@Test func absentSourceStillRequiresDestinationFile() async throws {
		let server = SettingsServer(listing: .missingFile)
		let (detail, review) = try await setup(server, move: true)
		await detail.edits.submit(review)
		await server.finish(success: true)
		await detail.edits.check(7)
		#expect(await server.lookups.last == "/Archive/Harbor/")
		#expect(detail.edits.problems[7] == .moving)
		#expect(detail.fileSnapshot.rows?.first?.path == "/Films/Harbor/film.mkv")
		#expect(await server.writes == 1)
	}

	@Test func collisionAfterReviewPreventsWrite() async throws {
		let server = SettingsServer()
		let (detail, review) = try await setup(server, move: true)
		await server.collide()
		await detail.edits.submit(review)
		#expect(await server.writes == 0)
		#expect(detail.edits.problems[7] == .conflict)
	}

	@Test func staleTagsPreventOverwritingAnotherEditor() async throws {
		let server = SettingsServer()
		let (detail, review) = try await setup(server)
		await server.changeTags()
		let saved = await detail.edits.submit(review)
		#expect(!saved)
		#expect(await server.writes == 0)
		#expect(detail.edits.problems[7] == .conflict)
		#expect(detail.movie.value?.metadata.tags?.isEmpty == true)
	}

	@Test func lostMoveRemainsReadOnlyAcrossChecks() async throws {
		let server = SettingsServer()
		let (detail, review) = try await setup(server, move: true)
		await server.lose()
		await detail.edits.submit(review)
		await detail.edits.check(7)
		#expect(detail.edits.problems[7] == .moving)
		await detail.edits.save(7, change: .monitored(true))
		await server.finish(success: false)
		await detail.edits.check(7)
		#expect(detail.edits.problems[7] == .reverted)
		#expect(await server.writes == 1)
	}

	@Test(arguments: [true, false]) func moveRequiresDiskNotAnEcho(_ success: Bool) async throws {
		let server = SettingsServer()
		let (detail, review) = try await setup(server, move: true)
		await detail.edits.submit(review)
		#expect(await server.flag == "moveFiles=true")
		#expect(detail.edits.pending[7] != nil)
		#expect(detail.edits.unverifiedMovieIDs == [7])
		await detail.loadMovie()
		await detail.files.load()
		#expect(detail.fileSnapshot.rows?.first?.path == "/Films/Harbor/film.mkv")
		await detail.edits.submit(review)
		await server.finish(success: success)
		await detail.edits.check(7)
		#expect(await server.writes == 1)
		#expect(await server.fileReads >= 2)
		#expect(detail.fileSnapshot.rows?.first?.path == (success ? "/Archive/Harbor/film.mkv" : "/Films/Harbor/film.mkv"))
		#expect((detail.edits.pending[7] == nil) == success)
		#expect(detail.edits.unverifiedMovieIDs.contains(7) == !success)
		#expect((detail.edits.problems[7] == nil) == success)
	}
}
