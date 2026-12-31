import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

actor LibraryServer: RadarrTransport {
	enum Mode { case partial, lost, changed, offline, success, wrongFolder }
	private var mode = Mode.partial
	private(set) var writes = 0
	private(set) var scans = 0
	private var removalGate: ManualTick?
	private var scanGate: ManualTick?
	func gateScan(_ gate: ManualTick) { scanGate = gate }
	private var inventoryEvent: (@MainActor @Sendable () -> Void)?
	func onInventory(_ event: @escaping @MainActor @Sendable () -> Void) { inventoryEvent = event }
	private var inventoryGate: ManualTick?
	func gateInventory(_ gate: ManualTick) { inventoryGate = gate }
	private var deleting = false
	func gateRemoval(_ gate: ManualTick) { removalGate = gate }
	func set(_ mode: Mode) { self.mode = mode }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		let body: String
		let firstPath = mode == .wrongFolder ? "/Other/A" : "/Films/A"
		let first = #"{"id":11,"tmdbId":1,"path":"\#(firstPath)"}"#
		let second = #"{"id":12,"tmdbId":2,"path":"/Films/B"}"#
		let added = writes > 0 && mode != .lost
		let both = added && mode == .success
		switch (request.httpMethod, url.lastPathComponent) {
		case ("GET", "status"): return try await Probe().send(request)
		case ("GET", "rootfolder"):
			scans += 1
			if mode == .offline { throw URLError(.timedOut) }
			let names = (added || mode == .changed ? [] : ["A"]) + (both ? [] : ["B"]) + ["Unknown"]
			let folders = names.map { #"{"name":"\#($0)","path":"/Films/\#($0)"}"# }.joined(separator: ",")
			body = #"[{"id":9,"path":"/Films","accessible":true,"unmappedFolders":[\#(folders)]}]"#
		case ("GET", "qualityprofile"):
			if let gate = scanGate {
				scanGate = nil
				await gate.wait()
			}
			body = #"[{"id":7,"name":"HD"}]"#
		case ("GET", "movie") where url.path.hasSuffix("/importlist/movie"):
			body = #"[{"tmdbId":1,"isExisting":true}]"#
		case ("GET", "movie") where url.query == "tmdbId=1": body = added ? "[\(first)]" : "[]"
		case ("GET", "movie") where url.query == "tmdbId=2": body = both ? "[\(second)]" : "[]"
		case ("GET", "movie"):
			if deleting {
				deleting = false
				await removalGate?.wait()
				throw URLError(.timedOut)
			}
			let folder = removalGate == nil ? "/Other/C" : "/Films/a/Disc"
			let existing = #"{"id":13,"tmdbId":3,"path":"\#(folder)"}"#
			body = "[" + ([existing] + (added ? [first] : []) + (both ? [second] : [])).joined(separator: ",") + "]"
			if let event = inventoryEvent {
				inventoryEvent = nil
				await event()
			}
			if let gate = inventoryGate {
				inventoryGate = nil
				await gate.wait()
			}
		case ("DELETE", "13"):
			await removalGate?.wait()
			deleting = true
			throw URLError(.timedOut)
		case ("GET", "lookup"):
			body =
				url.query == "term=Unknown"
				? "[]"
				: #"""
				[{"tmdbId":1,"title":"Harbor","year":1954},{"tmdbId":2,"title":"Harbor","year":2024},
				{"tmdbId":3,"title":"Harbor","year":1989}]
				"""#
		case ("POST", "import"):
			#expect(url.path.hasSuffix("/movie/import"))
			writes += 1
			if mode == .lost { throw URLError(.timedOut) }
			body = mode == .success ? "[\(second),\(first)]" : "[\(first)]"
		default: Issue.record("Unexpected operation"); throw URLError(.unsupportedURL)
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct LibraryImportTests {
	private let server = LibraryServer()

	private func review() async throws -> LibraryImport.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: server)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://movies.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		let model = LibraryImport.Model(session: session)
		await model.scan()
		try #require(model.rows.count == 3)
		let matches = try await model.lookup(#require(MovieLookupQuery(.title, "Harbor")))
		#expect(matches.map(\.year) == [1954, 2024, 1989])
		try #require(matches.count == 3)
		let unknown = try await model.lookup(#require(MovieLookupQuery(.title, "Unknown")))
		#expect(unknown.isEmpty)
		model.profile = try #require(model.profiles.first)
		model.choose(matches[2], for: model.rows[0])
		#expect(!model.canSubmit)
		model.choose(matches[0], for: model.rows[0])
		model.choose(matches[0], for: model.rows[1])
		#expect(!model.canSubmit)
		model.choose(matches[1], for: model.rows[1])
		#expect(model.canSubmit)
		return model
	}

	@Test(arguments: [LibraryServer.Mode.partial, .success])
	func reconcilesByIdentityAndRescans(_ mode: LibraryServer.Mode) async throws {
		let model = try await review()
		await server.set(mode)
		await model.submit()
		#expect(await server.scans == 3)
		#expect(model.rows.map(\.name) == (mode == .success ? ["Unknown"] : ["B", "Unknown"]))
		#expect(model.confirmed == (mode == .success ? 2 : 1))
		#expect(model.pendingCount == (mode == .success ? 0 : 1))
		#expect(!model.canSubmit)
		await model.submit()
		#expect(await server.writes == 1)
	}

	@Test func movieActivityDuringCredentialLookupPreventsImport() async throws {
		let model = try await review()
		try await revokeDuringCredential(model.session, event: .movie) { await model.submit() }
		#expect(await server.writes == 0)
		#expect(model.pendingCount == 0)
		#expect(model.session.additions.attempts.isEmpty)
	}

	@Test func wrongFolderCannotUnlockImportThroughLookupAddDiscoverOrRemoval() async throws {
		let model = try await review()
		let session = model.session
		await server.set(.lost)
		await model.submit()
		await server.set(.wrongFolder)
		let lookup = MovieLookup.Model(session: session, pause: {})
		lookup.text = "Harbor"
		await lookup.run(lookup.request)
		let movie = try #require(lookup.results?.first)
		lookup.select(movie)
		await lookup.run(lookup.request)
		#expect(lookup.destination == .detail(11))
		#expect(session.additions[1] == .uncertain)
		let add = MovieAdd.Model(session: session, movie: movie)
		await add.checkLibrary()
		#expect(add.uncertain && add.savedID == nil)
		let discover = Discover.Model(session: session)
		await discover.refresh()
		#expect(discover.picks?.first?.existing == true)
		#expect(discover.results[1] == .uncertain)
		await discover.checkPending()
		#expect(discover.results[1] == .uncertain)
		await model.scan()
		#expect(model.pendingCount == 2)
		let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
		let list = Movies.Model(session: session, defaults: defaults)
		await list.refresh()
		let removal = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		removal.selection = [11]
		removal.review()
		#expect(removal.pending == nil)
		await server.set(.success)
		await add.checkLibrary()
		#expect(add.savedID == 11)
		#expect(model.pendingCount == 1 && session.additions[1] == nil)
		await model.scan()
		#expect(model.pendingCount == 0 && session.additions.attempts.isEmpty)
		removal.review()
		#expect(removal.pending != nil)
		#expect(await server.writes == 1)
	}

	@Test(arguments: [true, false])
	func removalReservesOverlappingImportThroughReadback(deleteFiles: Bool) async throws {
		let model = try await review()
		let gate = ManualTick()
		await server.gateRemoval(gate)
		let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
		let list = Movies.Model(session: model.session, defaults: defaults)
		await list.refresh()
		let removal = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		removal.selection = [13]
		removal.deleteFiles = deleteFiles
		removal.review()
		let scan = ManualTick()
		await server.gateScan(scan)
		let importing = Task {
			defer { scan.ticks.continuation.finish() }
			if deleteFiles { await model.submit() } else { await model.scan() }
		}
		let profile = try await scan.next()
		let task = Task {
			defer { gate.ticks.continuation.finish() }
			await removal.confirm()
		}
		let deletion: CheckedContinuation<Void, Never>
		do {
			defer { profile.resume() }
			deletion = try await gate.next()
		}
		await importing.value
		if deleteFiles { #expect(model.problem == .changed) }
		#expect(model.canSubmit == !deleteFiles)
		deletion.resume()
		let readback = try await gate.next()
		#expect(model.canSubmit == !deleteFiles)
		if deleteFiles { await model.submit() }
		readback.resume()
		await task.value
		#expect(removal.uncertain)
		#expect(model.canSubmit == !deleteFiles)
		#expect(await server.writes == 0)
		let first = try #require(model.rows.first)
		let match = try #require(model.selected[first.id])
		model.choose(nil, for: first)
		#expect(model.canSubmit)
		model.choose(match, for: first)
		removal.dismissResult()
		#expect(model.canSubmit)
	}

	@Test func removalHonorsFolderLockEvenWhenAnotherMovieOccupiesIt() async throws {
		let model = try await review()
		let session = model.session
		let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
		let list = Movies.Model(session: session, defaults: defaults)
		await list.refresh()
		let removal = MovieRemoval.Model(library: list, rows: try #require(list.movies))
		removal.selection = [13]
		removal.deleteFiles = true
		try #require(removal.ready)
		session.libraryImports[Data("/Other/C".utf8)] = 1
		#expect(!removal.ready)
	}

	@Test(arguments: [RadarrSession.Addition.submitting, .uncertain])
	func discoverExclusionBlocksReviewedImport(_ state: RadarrSession.Addition) async throws {
		let model = try await review()
		let attempt = model.session.exclusions.reserve(1)
		if state == .uncertain { model.session.exclusions.markUncertain(1, attempt: attempt) }
		#expect(!model.canSubmit)
		await model.submit()
		#expect(await server.writes == 0)
		model.session.exclusions.release(1, attempt: attempt, confirmation: .excluded)
		#expect(model.canSubmit)
	}

	@Test func movieActivityInvalidatesInventoryForSameAttempts() async throws {
		let writer = try await review()
		let session = writer.session
		await server.set(.lost)
		await writer.submit()
		let paths = session.libraryImports
		let attempts = session.additions.attempts
		try #require(paths.count == 2 && attempts.count == 2)
		let rows = writer.rows
		await server.set(.success)
		await server.onInventory { session.recordActivity(.movie) }
		await writer.scan()
		#expect(writer.stale && !writer.busy)
		#expect(writer.rows == rows && writer.confirmed == 0)
		#expect(session.libraryImports == paths)
		for (id, attempt) in attempts {
			#expect(session.additions.pending(id) === attempt)
			#expect(attempt.confirmation == nil)
		}
		await writer.scan()
		#expect(writer.ready && writer.confirmed == 2)
		#expect(writer.pendingCount == 0 && session.additions.attempts.isEmpty)
		#expect(await server.writes == 1)
	}

	@Test func staleInventoryCannotReleaseReplacementAtSamePath() async throws {
		let writer = try await review()
		let session = writer.session
		let row = try #require(writer.rows.first)
		let movie = try #require(writer.selected[row.id])
		await server.set(.lost)
		await writer.submit()
		let reader = LibraryImport.Model(session: session)
		let gate = ManualTick()
		await server.set(.success)
		await server.gateInventory(gate)
		let old = Task {
			defer { gate.ticks.continuation.finish() }
			await reader.scan()
		}
		let held = try await gate.next()
		do {
			defer { held.resume() }
			let add = MovieAdd.Model(session: session, movie: movie)
			await add.checkLibrary()
			try #require(add.savedID == 11)
			await server.set(.lost)
			await writer.scan()
			writer.choose(movie, for: row)
			try #require(writer.canSubmit)
			await writer.submit()
			try #require(writer.pendingCount == 2)
		}
		await old.value
		// The second submission invalidated the entire inventory, including the unchanged attempt.
		#expect(reader.stale)
		#expect(session.libraryImports[row.id] == movie.id)
		#expect(session.additions[movie.id] == .uncertain)
		#expect(session.additions[2] == .uncertain)
		#expect(writer.pendingCount == 2)
		await server.set(.success)
		await reader.scan()
		#expect(writer.pendingCount == 0)
		#expect(await server.writes == 2)
	}

	@Test func inventoryConfirmationReachesOpenAddAndDiscover() async throws {
		let writer = try await review()
		let row = try #require(writer.rows.first)
		let movie = try #require(writer.selected[row.id])
		await server.set(.lost)
		await writer.submit()
		let add = MovieAdd.Model(session: writer.session, movie: movie)
		let discover = Discover.Model(session: writer.session)
		await server.set(.success)
		await writer.scan()
		await server.set(.lost)
		#expect(!add.canAdd)
		await add.checkLibrary()
		await discover.checkPending()
		#expect(add.savedID == 11)
		#expect(discover.results[1] == .owned)
		#expect(discover.results[2] == .owned)
		#expect(await server.writes == 1)
	}

	@Test func lostReplyLocksBothFolderAndMovieAcrossNavigation() async throws {
		let model = try await review()
		await server.set(.lost)
		await model.submit()
		let reopened = LibraryImport.Model(session: model.session)
		await reopened.scan()
		#expect(reopened.pendingCount == 2)
		#expect(model.session.additions[1] == .uncertain)
		await model.submit()
		#expect(await server.writes == 1)
		await server.set(.success)
		await reopened.scan()
		#expect(reopened.pendingCount == 0)
		await model.scan()
		#expect(model.confirmed == 2)
		#expect(await server.writes == 1)
	}

	@Test(arguments: [LibraryServer.Mode.changed, .offline])
	func stalePreflightDoesNotWrite(_ mode: LibraryServer.Mode) async throws {
		let model = try await review()
		await server.set(mode)
		await model.submit()
		#expect(!model.canSubmit)
		await model.submit()
		#expect(await server.writes == 0)
	}
}
