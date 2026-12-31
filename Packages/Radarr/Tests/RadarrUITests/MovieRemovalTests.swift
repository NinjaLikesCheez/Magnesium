import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor RemovalTransport: RadarrTransport {
	enum Mode { case normal, changed, partial, readded, missingExclusion, lostRead, unsupported, overlap, rootFailure }
	let mode: Mode
	private(set) var operations: [String] = []
	private var reads = 0
	private let first: String
	private let second: String
	private let root: String
	private var preflightMovie: String?
	private let gated: Bool

	init(_ mode: Mode = .normal, path: String? = "/films/A", gated: Bool = false) {
		self.mode = mode
		self.gated = gated
		let windows = path?.hasPrefix("C:") == true
		root = windows ? #"C:\\Films"# : "/films"
		let other = windows ? #"C:\\Films\\B"# : "/films/B"
		second = #"{"id":8,"tmdbId":80,"title":"Aurora","path":"\#(other)"}"#
		first = Self.movie(path: path)
	}

	private static func movie(path: String?) -> String {
		let escaped = path?.replacingOccurrences(of: "\\", with: "\\\\")
		let folder = escaped.map { ",\"path\":\"\($0)\"" } ?? ""
		return #"{"id":7,"tmdbId":70,"title":"Harbor","movieFileId":31\#(folder)}"#
	}

	private var readEvent: (@MainActor @Sendable () -> Void)?
	private var duringExclusions = false
	func onRead(exclusions: Bool, perform: @escaping @MainActor @Sendable () -> Void) {
		duringExclusions = exclusions
		readEvent = perform
	}

	func release(with path: String?) { preflightMovie = Self.movie(path: path) }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		operations.append("\(request.httpMethod ?? "") \(url.lastPathComponent)")
		var status = 200
		let body: String
		switch (request.httpMethod, url.lastPathComponent) {
		case ("GET", "rootfolder"):
			if mode == .rootFailure { throw URLError(.timedOut) }
			body = #"[{"id":1,"path":"\#(root)","accessible":true}]"#
		case ("GET", "movie"):
			reads += 1
			if mode == .lostRead, reads == 3 { throw URLError(.timedOut) }
			if mode == .readded, reads >= 3 {
				body = #"[{"id":9,"tmdbId":70,"title":"Harbor Restored"},\#(second)]"#
			} else if mode == .overlap, reads == 2 {
				body = #"[\#(first),{"id":8,"tmdbId":80,"title":"Aurora","path":"/films/A/disc"}]"#
			} else if gated, reads == 2 {
				let deadline = ContinuousClock.now + .seconds(5)
				while preflightMovie == nil, ContinuousClock.now < deadline {
					try await Task.sleep(for: .milliseconds(5))
				}
				let updated = try #require(preflightMovie)
				body = "[\(updated),\(second)]"
			} else if mode == .changed, reads == 2 {
				body = "[\(first.replacingOccurrences(of: "31", with: "32")),\(second)]"
			} else {
				body = reads < 3 ? "[\(first),\(second)]" : "[\(second)]"
			}
		case ("GET", "7"): body = first
		case ("GET", "8"): body = second
		case ("DELETE", "7"):
			if mode == .unsupported { status = 405 }
			if mode == .lostRead { throw URLError(.timedOut) }
			body = ""
		case ("DELETE", "editor") where mode == .partial: throw URLError(.timedOut)
		case ("GET", "paged"):
			body = mode == .missingExclusion
				? #"{"page":1,"pageSize":250,"totalRecords":0,"records":[]}"#
				: #"{"page":1,"pageSize":250,"totalRecords":1,"records":[{"id":1,"tmdbId":70}]}"#
		default: throw URLError(.unsupportedURL)
		}
		if let event = readEvent, duringExclusions ? url.lastPathComponent == "paged" : reads == 3 {
			readEvent = nil
			await event()
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct MovieRemovalTests {
	private func library(_ transport: RemovalTransport) async throws -> Movies.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		let model = Movies.Model(session: session, defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
		await model.refresh()
		return model
	}

	@Test(arguments: [#"C:\Films\a"#, "c:/films/A/", #"C:\Films\A\Disc"#, #"C:\Films"#,
		#"C:\Films\B\..\A"#, #"C:\Films/A"#, "/Films/A", "relative"])
	func pendingImportInvalidatesDeletionReview(_ path: String) async throws {
		let spy = RemovalTransport(path: #"C:\Films\A"#)
		let list = try await library(spy)
		let model = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		model.selection = [7]
		model.deleteFiles = true
		list.session.libraryImports[Data(#"C:\Films\AB"#.utf8)] = 90
		model.review()
		try #require(model.pending != nil)
		list.session.libraryImports[Data(path.utf8)] = 91
		#expect(!model.ready)
		await model.confirm()
		#expect(model.problem == .stale && model.submitted == nil)
		#expect(await spy.operations == ["GET movie"])
	}

	@Test func importStartingDuringPreflightStopsDeletion() async throws {
		let spy = RemovalTransport(gated: true)
		let list = try await library(spy)
		let model = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		model.selection = [7]
		model.deleteFiles = true
		model.review()
		let confirmation = Task { await model.confirm() }
		let deadline = ContinuousClock.now + .seconds(3)
		while await spy.operations.count < 2, ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(5))
		}
		list.session.libraryImports[Data("/films/A/Disc".utf8)] = 91
		await spy.release(with: "/films/A")
		await confirmation.value
		#expect(model.problem == .stale && model.submitted == nil)
		#expect(await spy.operations == ["GET movie", "GET movie"])
	}

	@Test func movieActivityInvalidatesDeletionReview() async throws {
		let spy = RemovalTransport()
		let list = try await library(spy)
		let model = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		model.selection = [7]
		model.review()
		try #require(model.pending != nil)
		list.session.recordActivity(.movie)
		await model.confirm()
		#expect(model.problem == .stale)
		#expect(await spy.operations == ["GET movie"])
	}

	@Test func removalPrunesOnlyRemovedBulkSelections() async throws {
		let list = try await library(RemovalTransport())
		let rows = try #require(list.movies)
		list.bulkSelection = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
		let model = MovieRemoval.Model(library: list, rows: rows)
		model.selection = [7]
		model.review()
		await model.confirm()
		#expect(Set(list.bulkSelection.keys) == [8])
	}

	@Test func cancellationAndChangedSelectionDoNotReadOrWrite() async throws {
		let spy = RemovalTransport()
		let list = try await library(spy)
		let model = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		#expect(!model.deleteFiles && !model.addImportExclusion)
		model.selection = [7]
		model.review()
		model.cancel()
		await model.confirm()
		model.review()
		model.selection.insert(8)
		await model.confirm()
		#expect(await spy.operations == ["GET movie"])
	}

	@Test(arguments: [nil, "", "   "] as [String?])
	func missingFolderBlocksOnlyFileDeletion(path: String?) async throws {
		let spy = RemovalTransport(path: path)
		let list = try await library(spy)
		let model = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		model.selection = [7, 8]
		model.deleteFiles = true
		model.review()
		#expect(!model.ready && model.pending == nil)
		await model.confirm()
		#expect(await spy.operations == ["GET movie"])
		model.selection = [7]
		model.deleteFiles = false
		let key = Data("/films/A/Disc".utf8)
		list.session.libraryImports[key] = 70
		#expect(!model.ready)
		list.session.libraryImports[key] = 91
		model.review()
		await model.confirm()
		#expect(model.removed == [7])
		#expect(await spy.operations == ["GET movie", "GET movie", "DELETE 7", "GET movie"])
	}

	@Test(arguments: [nil, "/films/moved", "", "   ", "/films/A"] as [String?])
	func folderRevalidatedBeforeDelete(path: String?) async throws {
		let spy = RemovalTransport(gated: true)
		let list = try await library(spy)
		let model = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		model.selection = [7]
		model.deleteFiles = true
		model.review()
		let confirmation = Task { await model.confirm() }
		let deadline = ContinuousClock.now + .seconds(3)
		while await spy.operations.count < 2, ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(5))
		}
		#expect(await spy.operations == ["GET movie", "GET movie"])
		await spy.release(with: path)
		await confirmation.value
		if path == "/films/A" {
			#expect(model.removed == [7])
			#expect(await spy.operations == ["GET movie", "GET movie", "GET rootfolder", "DELETE 7", "GET movie"])
		} else {
			#expect(model.problem == .stale && list.edits.removal == nil)
			#expect(await spy.operations == ["GET movie", "GET movie"])
		}
	}

	@Test func freshTopologyRequiredEvenForSingleVisibleRow() async throws {
		for mode in [RemovalTransport.Mode.overlap, .rootFailure] {
			let spy = RemovalTransport(mode)
			let list = try await library(spy)
			let model = MovieRemoval.Model(library: list, rows: try #require(list.movies).filter { $0.id == 7 })
			model.selection = [7]
			model.deleteFiles = true
			model.review()
			await model.confirm()
			#expect(model.problem != nil && model.submitted == nil && list.edits.removal == nil)
			#expect(await spy.operations == ["GET movie", "GET movie", "GET rootfolder"])
		}
	}

	@Test func changedFileStopsEntireBatch() async throws {
		let spy = RemovalTransport(.changed)
		let list = try await library(spy)
		let model = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		model.selection = [7, 8]
		model.deleteFiles = true
		model.review()
		await model.confirm()
		#expect(model.problem == .stale)
		#expect(await spy.operations == ["GET movie", "GET movie"])
	}

	@Test func refreshOrPendingExclusionInvalidatesReviewBeforeDispatch() async throws {
		let spy = RemovalTransport()
		let list = try await library(spy)
		let model = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		model.selection = [7]
		model.review()
		let exclusion = list.session.exclusions.reserve(70)
		list.session.exclusions.markUncertain(70, attempt: exclusion)
		await model.confirm()
		#expect(model.problem == .stale)
		list.session.exclusions.release(70, attempt: exclusion, confirmation: .excluded)
		model.review()
		await list.refresh()
		await model.confirm()
		#expect(await spy.operations == ["GET movie", "GET movie"])
	}

	@Test func partialResultInvalidatesOnlyMissingMovieAndChecksTMDBExclusion() async throws {
		let spy = RemovalTransport(.partial)
		let list = try await library(spy)
		let other = try await library(RemovalTransport())
		list.selected = 8
		other.selected = 7
		let removed = MovieDetail.Model(id: 7, session: list.session)
		let survivor = MovieDetail.Model(id: 8, session: list.session)
		await removed.loadMovie()
		await survivor.loadMovie()
		let model = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		model.selection = [7, 8]
		model.addImportExclusion = true
		model.review()
		await model.confirm()
		await model.confirm()
		#expect(model.removed == [7])
		#expect(model.excluded == [70])
		#expect(model.uncertain)
		#expect(list.selected == 8)
		#expect(list.movies?.map(\.id) == [8])
		#expect(removed.removed && removed.movie.value == nil)
		#expect(survivor.movie.value?.summary.id == 8)
		#expect(!survivor.edits.canEdit(8))
		#expect(other.edits.canEdit(8))
		await survivor.edits.save(8, change: .monitored(false))
		model.dismissResult()
		#expect(survivor.edits.canEdit(8))
		#expect(other.selected == 7 && other.movies?.count == 2)
		#expect(other.edits.removal == nil)
		let expected = ["GET movie", "GET 7", "GET 8", "GET movie", "DELETE editor", "GET movie", "GET paged"]
		#expect(await spy.operations == expected)
	}

	@Test func readdedMovieReplacesOldDestinationWithoutClaimingRemoval() async throws {
		let spy = RemovalTransport(.readded)
		let list = try await library(spy)
		list.selected = 7
		let detail = MovieDetail.Model(id: 7, session: list.session)
		await detail.loadMovie()
		let model = try #require(MovieRemoval.Model(detail: detail))
		model.addImportExclusion = true
		model.review()
		await model.confirm()
		#expect(model.removed == [] && model.excluded == [70])
		#expect(model.uncertain && list.edits.isRemoving(tmdbID: 70))
		#expect(detail.removed && list.selected == nil)
		#expect(model.remaining.map(\.displayTitle) == ["Harbor Restored"])
		#expect(list.movies?.map(\.id).sorted() == [8, 9])
		list.selected = 9
		await model.check()
		#expect(list.selected == 9 && model.uncertain)
		#expect(list.movies?.map(\.id).sorted() == [8, 9])
		#expect(await spy.operations.filter { $0.hasPrefix("DELETE") } == ["DELETE 7"])
	}

	@Test(arguments: [false, true])
	func movieActivityDuringReadbackRetainsRemoval(exclusions: Bool) async throws {
		let spy = RemovalTransport()
		let list = try await library(spy)
		list.selected = 7
		let detail = MovieDetail.Model(id: 7, session: list.session)
		await detail.loadMovie()
		let model = try #require(MovieRemoval.Model(detail: detail))
		model.deleteFiles = true
		model.addImportExclusion = exclusions
		model.review()
		await spy.onRead(exclusions: exclusions) { list.session.recordActivity(.movie) }
		await model.confirm()
		#expect(!model.busy && model.uncertain)
		#expect(list.edits.isRemoving(tmdbID: 70))
		let source = ImportSourceReservation(downloadID: nil, paths: ["/films/A/Disc"])
		#expect(model.overlapsDeletion(source))
		#expect(model.excluded == nil)
		if exclusions {
			#expect(model.removed == [7])
		} else {
			#expect(model.removed == nil)
			#expect(list.selected == 7 && !detail.removed)
			#expect(list.movies?.count == 2)
		}
		await model.check()
		#expect(model.removed == [7] && !model.uncertain)
		if exclusions { #expect(model.excluded == [70]) }
		#expect(list.selected == nil && detail.removed)
		#expect(!list.edits.isRemoving(tmdbID: 70))
		#expect(!model.overlapsDeletion(source))
		#expect(await spy.operations.filter { $0.hasPrefix("DELETE") } == ["DELETE 7"])
	}

	@Test func failedReadRetainsDestinationAndRechecksWithoutReplay() async throws {
		let spy = RemovalTransport(.lostRead)
		let list = try await library(spy)
		list.selected = 7
		let detail = MovieDetail.Model(id: 7, session: list.session)
		await detail.loadMovie()
		let model = try #require(MovieRemoval.Model(detail: detail))
		model.review()
		await model.confirm()
		#expect(model.removed == nil && model.uncertain)
		#expect(list.selected == 7 && !detail.removed)
		#expect(list.edits.removal === model)
		await model.check()
		#expect(model.removed == [7])
		#expect(list.selected == nil && detail.removed)
		#expect(await spy.operations == ["GET movie", "GET 7", "GET movie", "DELETE 7", "GET movie", "GET movie"])
	}

	@Test func missingExclusionDoesNotUndoVerifiedRemoval() async throws {
		let spy = RemovalTransport(.missingExclusion)
		let list = try await library(spy)
		let model = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		model.selection = [7]
		model.addImportExclusion = true
		model.review()
		await model.confirm()
		#expect(model.removed == [7] && model.excluded == [])
		#expect(model.uncertain)
		#expect(list.edits.isRemoving(tmdbID: 70))
		#expect(!list.edits.isRemoving(tmdbID: 80))
		await model.check()
		model.dismissResult()
		#expect(!list.edits.isRemoving(tmdbID: 70))
		#expect(await spy.operations.filter { $0.hasPrefix("DELETE") }.count == 1)
	}

	@Test func oldReviewCannotUseReplacedConnection() async throws {
		let spy = RemovalTransport()
		let list = try await library(spy)
		let model = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		model.selection = [7]
		model.review()
		try #require(ConnectionForm.Model(session: list.session).forget())
		await model.confirm()
		#expect(await spy.operations == ["GET movie"])
	}

	@Test func unsupportedDoesNotClaimSuccess() async throws {
		let spy = RemovalTransport(.unsupported)
		let list = try await library(spy)
		let model = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		model.selection = [7]
		model.review()
		await model.confirm()
		#expect(model.problem == .unsupported)
		#expect(list.movies?.count == 2 && list.edits.removal == nil)
	}
}
