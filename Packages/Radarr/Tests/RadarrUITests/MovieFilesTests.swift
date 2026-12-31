import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor FileServer: RadarrTransport {
	let bulkConflict: Bool
	var wantedReads = 0

	init(bulkConflict: Bool = false) { self.bulkConflict = bulkConflict }

	var writes: [String] = []
	var ids = [31, 32, 33]
	var edition = "Original"
	var failNextRead = false
	func replace() { ids[0] = 45 }
	private var readHook: (@MainActor @Sendable () -> Void)?
	func onFileReadAfterWrite(_ action: @escaping @MainActor @Sendable () -> Void) { readHook = action }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		let body: String
		let files = ids.map { id in
			#"""
			{"id":\#(id),"movieId":7,"relativePath":"\#(id).mkv","size":22,"indexerFlags":0,"edition":"\#(edition)",
			"quality":{"quality":{"id":4,"name":"HD"}},"languages":[{"id":1,"name":"English"}]}
			"""#
		}
		if request.httpMethod != "GET" { writes.append((request.httpMethod ?? "") + " " + url.path) }
		switch (request.httpMethod, url.path) {
		case ("GET", "/api/v3/system/status"): body = #"{"appName":"Radarr","version":"7.1.2.11103"}"#
		case ("GET", "/api/v3/movie/7"):
			let monitored = !bulkConflict || ids.contains(31)
			body = #"{"id":7,"title":"Harbor","path":"/films/Harbor","tmdbId":70,"monitored":\#(monitored),"hasFile":true}"#
		case ("GET", "/api/v3/moviefile"):
			if !writes.isEmpty, let hook = readHook {
				readHook = nil
				await hook()
			}
			#expect(url.query == "movieId=7")
			if failNextRead { failNextRead = false; throw URLError(.timedOut) }
			body = "[" + files.joined(separator: ",") + "]"
		case ("GET", "/api/v3/extrafile"):
			#expect(url.query == "movieId=7")
			body = ids.contains(32) ? #"[{"movieId":7,"relativePath":"32.srt","type":"subtitle"}]"# : "[]"
		case ("GET", "/api/v3/qualitydefinition"): body = #"[{"quality":{"id":4,"name":"HD"}}]"#
		case ("GET", "/api/v3/language"): body = #"[{"id":1,"name":"English"}]"#
		case ("GET", "/api/v3/wanted/missing"):
			wantedReads += 1
			body = #"{"page":1,"pageSize":50,"totalRecords":0,"records":[]}"#
		case ("DELETE", "/api/v3/moviefile/32"):
			ids.removeAll { $0 == 32 }
			body = ""
		case ("DELETE", "/api/v3/moviefile/bulk"):
			let data = try #require(request.httpBody)
			#expect(try JSONDecoder().decode([String: [Int]].self, from: data) == ["movieFileIds": [31, 33]])
			ids.removeFirst()
			if bulkConflict {
				let response = try #require(HTTPURLResponse(url: url, statusCode: 409, httpVersion: nil, headerFields: nil))
				return (Data(), response)
			}
			failNextRead = true
			throw URLError(.timedOut)
		case ("PUT", "/api/v3/moviefile/31"):
			edition = try #require(JSONDecoder().decode(MovieFile.self, from: request.httpBody ?? Data()).edition)
			throw URLError(.timedOut)
		default: throw URLError(.unsupportedURL)
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct MovieFilesTests {
	private func manager(_ server: FileServer) async throws -> (MovieDetail.Model, MovieFiles.Model) {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: server)
		let connection = ConnectionForm.Model(session: session)
		connection.address = "https://server.invalid"
		connection.secret = UUID().uuidString
		await connection.test()
		try #require(connection.save())
		let detail = MovieDetail.Model(id: 7, session: session)
		await detail.loadMovie()
		await detail.files.load()
		let model = try #require(MovieFiles.Model(detail: detail))
		await model.loadOptions()
		return (detail, model)
	}

	@Test func singleDeletionRequiresCurrentReviewAndRefreshesWanted() async throws {
		let server = FileServer()
		let (detail, model) = try await manager(server)
		let session = try #require(detail.edits.session)
		let wanted = WantedMovies.Model(session: session)
		await detail.extras.load()
		#expect(detail.extras.value?.count == 1)
		await wanted.load()
		#expect(!wanted.needsSearchRefresh)
		model.selection = [32]
		model.reviewDeletion()
		model.cancelReview()
		await model.confirmDeletion()
		#expect(await server.writes.isEmpty)
		#expect(detail.extras.value?.count == 1)
		model.reviewDeletion()
		#expect(model.deletionWarning.contains("linked extras"))
		#expect(model.deletionWarning.contains("subtitles and metadata"))
		await model.confirmDeletion()
		#expect(model.outcomes == [32: .absent])
		#expect(detail.extras.value == nil)
		#expect(detail.extras.retry != nil)
		await detail.extras.load()
		#expect(detail.extras.value?.isEmpty == true)
		#expect(wanted.needsSearchRefresh)
		await wanted.refreshAfterSearch()
		#expect(wanted.movies?.isEmpty == true)
		#expect(!wanted.needsSearchRefresh)
		#expect(await server.writes == ["DELETE /api/v3/moviefile/32"])
	}

	@Test func activityAfterReviewStopsDeletion() async throws {
		let server = FileServer()
		let (detail, model) = try await manager(server)
		model.selection = [32]
		model.reviewDeletion()
		detail.edits.session?.recordActivity(.movie)
		await model.confirmDeletion()
		#expect(model.problem == .stale)
		#expect(await server.writes.isEmpty)
	}

	@Test(arguments: [false, true], [false, true])
	func supersededReadBackCannotVerifyDeletion(diskChanged: Bool, recheck: Bool) async throws {
		let server = FileServer()
		let (detail, model) = try await manager(server)
		let session = try #require(detail.edits.session)
		model.selection = [32]
		model.reviewDeletion()
		if recheck {
			await model.confirmDeletion()
			try #require(model.outcomes == [32: .absent])
		}
		let original = model.files
		await server.onFileReadAfterWrite {
			if diskChanged {
				session.edits.reconcileFiles(7, movie: nil, files: original, deletion: false)
			} else {
				session.recordActivity(.movie)
			}
		}
		if recheck { await model.check() } else { await model.confirmDeletion() }
		#expect(model.outcomes == [32: .unknown])
		#expect(model.monitoring == "Monitoring not verified")
		if diskChanged || !recheck { #expect(detail.files.value?.compactMap(\.id) == [31, 32, 33]) }
		await model.check()
		#expect(model.outcomes == [32: .absent])
		#expect(model.monitoring == "Monitored")
		#expect(await server.writes == ["DELETE /api/v3/moviefile/32"])
	}

	@Test func replacedFileBlocksCorrection() async throws {
		let server = FileServer()
		let (_, model) = try await manager(server)
		model.edit(31)
		model.draft?.edition = "Extended"
		await server.replace()
		await model.save()
		#expect(model.problem == .stale)
		#expect(await server.writes.isEmpty)
	}

	@Test func lostReplyReconcilesCorrectionAndInvalidatesWanted() async throws {
		let server = FileServer()
		let (detail, model) = try await manager(server)
		let before = detail.edits.fileRevision
		model.edit(31)
		model.draft?.edition = "Extended"
		await model.save()
		#expect(detail.edits.fileRevision != before)
		#expect(detail.files.value?.first?.edition == "Extended")
		#expect(model.outcomes == [31: .corrected])
		#expect(await server.writes == ["PUT /api/v3/moviefile/31"])
	}

	@Test func bulkConflictReconcilesPartialDeletionWithoutReplay() async throws {
		let server = FileServer(bulkConflict: true)
		let (detail, model) = try await manager(server)
		let session = try #require(detail.edits.session)
		let wanted = WantedMovies.Model(session: session)
		await wanted.load()
		#expect(!wanted.needsSearchRefresh)
		await detail.extras.load()
		#expect(detail.extras.value?.count == 1)
		model.selection = [31, 33]
		model.reviewDeletion()
		await model.confirmDeletion()
		#expect(model.problem == nil)
		#expect(model.review == nil)
		#expect(model.outcomes == [31: .absent, 33: .present])
		#expect(detail.files.value?.compactMap(\.id) == [32, 33])
		#expect(model.monitoring == "Unmonitored")
		#expect(detail.extras.value == nil)
		#expect(detail.extras.retry != nil)
		#expect(wanted.needsSearchRefresh)
		await wanted.refreshAfterSearch()
		#expect(!wanted.needsSearchRefresh)
		#expect(await server.wantedReads == 2)
		await model.check()
		model.reviewDeletion()
		await model.confirmDeletion()
		#expect(await server.writes == ["DELETE /api/v3/moviefile/bulk"])
	}

	@Test func exactConfirmationAndPartialReadbackNeverReplay() async throws {
		let server = FileServer()
		let (detail, model) = try await manager(server)
		model.selection = [31, 33]
		await model.confirmDeletion()
		model.reviewDeletion()
		model.selection = [31]
		await model.confirmDeletion()
		#expect(await server.writes.isEmpty)
		model.selection = [31, 33]
		model.reviewDeletion()
		await model.confirmDeletion()
		#expect(model.outcomes == [31: .unknown, 33: .unknown])
		await model.check()
		await model.confirmDeletion()
		#expect(model.outcomes == [31: .absent, 33: .present])
		#expect(detail.files.value?.compactMap(\.id) == [32, 33])
		#expect(!detail.removed)
		#expect(await server.writes == ["DELETE /api/v3/moviefile/bulk"])
	}
}
