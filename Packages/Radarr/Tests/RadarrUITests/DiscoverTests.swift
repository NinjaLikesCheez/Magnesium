import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor DiscoverTransport: RadarrTransport {
	private(set) var writes: [Int] = []
	private(set) var exclusionReads = 0
	private var firstSnapshot: (@MainActor @Sendable () async -> Void)?
	func onFirstSnapshot(_ action: @escaping @MainActor @Sendable () async -> Void) {
		firstSnapshot = action
	}
	private var finalCheck: (@MainActor @Sendable () async throws -> Void)?
	private var rootPath = "/Movies"
	func replaceRoot() { rootPath = "/Other" }
	func onFinalCheck(_ action: @escaping @MainActor @Sendable () async throws -> Void) {
		finalCheck = action
	}

	private var owned = Set<Int>()
	private var excluded = Set<Int>()
	private var exclusionAfterFirstWrite: Int?
	private var exclusionDuringFolderValidation: Int?
	private var replacementFeed: String?
	private var unavailable = false
	func replaceFeed(with feed: String) { replacementFeed = feed }
	func excludeAfterFirstWrite(_ id: Int) { exclusionAfterFirstWrite = id }
	func excludeOnNextFolderRead(_ id: Int) { exclusionDuringFolderValidation = id }
	func own(_ id: Int) { owned.insert(id) }
	func exclude(_ id: Int) { excluded.insert(id) }
	func failFeed() { unavailable = true }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		let body: String
		var status = 200
		switch url.lastPathComponent {
		case "status": return try await Probe().send(request)
		case "rootfolder":
			if let id = exclusionDuringFolderValidation {
				excluded.insert(id)
				exclusionDuringFolderValidation = nil
			}
			body = #"[{"id":1,"path":"\#(rootPath)","accessible":true}]"#
		case "qualityprofile": body = #"[{"id":2,"name":"HD"}]"#
		case "tag": body = "[]"
		case "paged":
			exclusionReads += 1
			// The first read checks the batch item; the second follows root validation.
			if exclusionReads == 2, let action = finalCheck {
				finalCheck = nil
				try await action()
			}
			let records = excluded.map { #"{"id":\#($0),"tmdbId":\#($0)}"# }.joined(separator: ",")
			body = #"{"page":1,"pageSize":250,"totalRecords":\#(excluded.count),"records":[\#(records)]}"#
			if let action = firstSnapshot {
				firstSnapshot = nil
				await action()
			}
		case "movie" where url.path.hasSuffix("/importlist/movie"):
			if unavailable { throw URLError(.cancelled) }
			body = replacementFeed ?? """
				[{"tmdbId":1,"title":"Harbor","isRecommendation":true},
				 {"tmdbId":1,"isTrending":true}, {"tmdbId":2,"title":"Pier","isPopular":true},
				 {"tmdbId":3,"title":"Island","isPopular":true},
				 {"tmdbId":4,"isExcluded":true}, {"tmdbId":5,"isExisting":true}]
				"""
		case "movie" where request.httpMethod == "GET":
			let id = try #require(Int(url.query?.dropFirst("tmdbId=".count) ?? ""))
			body = owned.contains(id) ? #"[{"id":91,"tmdbId":\#(id)}]"# : "[]"
		case "movie", "exclusions":
			#expect(request.httpMethod == "POST")
			let data = try #require(request.httpBody)
			let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
			let id = try #require(fields["tmdbId"] as? Int)
			writes.append(id)
			if writes.count == 1, let exclusionAfterFirstWrite { excluded.insert(exclusionAfterFirstWrite) }
			if id == 3 { throw URLError(.timedOut) }
			status = id == 2 && writes.filter({ $0 == 2 }).count == 1 ? 400 : 201
			body = #"{"id":91,"tmdbId":\#(id)}"#
		default: throw RadarrError.invalidURL
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct DiscoverTests {
	private let transport = DiscoverTransport()

	private func loaded() async throws -> Discover.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		let model = Discover.Model(session: session)
		await model.refresh()
		for pick in model.visible { model.toggle(pick) }
		return model
	}

	@Test func noListsStillShowsOtherFeedsAndStaleResultsCannotWrite() async throws {
		let model = try await loaded()
		#expect(model.selected.map(\.id) == [1, 2, 3])
		model.source = .lists
		#expect(model.visible.isEmpty)
		model.source = .trending
		#expect(model.visible.map(\.id) == [1])
		model.source = .recommended
		#expect(model.visible.map(\.id) == [1])
		await transport.failFeed()
		await model.refresh()
		#expect(model.stale && model.problem != nil)
		#expect(model.visible.map(\.id) == [1])
		model.beginReview(.exclude)
		#expect(model.review == nil)
		await model.submit(.exclude)
		#expect(await transport.writes.isEmpty)
	}

	@Test func refreshMakesFormerlyExcludedAndOwnedMoviesSelectable() async throws {
		let model = try await loaded()
		#expect(model.results[4] == .excluded)
		#expect(model.results[5] == .owned)
		model.clearSelection()
		await transport.replaceFeed(with: #"[{"tmdbId":4},{"tmdbId":5}]"#)
		await model.refresh()
		#expect(model.results[4] == nil)
		#expect(model.results[5] == nil)
		for pick in model.visible { model.toggle(pick) }
		model.beginReview(.add)
		#expect(model.review?.movies.map(\.id) == [4, 5])
	}

	@Test func pendingLibraryImportBlocksReviewedExclusion() async throws {
		let model = try await loaded()
		model.clearSelection()
		model.toggle(try #require(model.visible.first { $0.id == 1 }))
		model.beginReview(.exclude)
		try #require(model.review?.movies.map(\.id) == [1])
		model.session.libraryImports[Data("/Movies/A".utf8)] = 1
		await model.submit(.exclude)
		#expect(await transport.writes.isEmpty)
		#expect(model.session.exclusions[1] == nil)
		model.session.libraryImports.removeAll()
		model.beginReview(.exclude)
		await model.submit(.exclude)
		#expect(await transport.writes == [1])
	}

	@Test func noWriteWithoutMatchingReview() async throws {
		let model = try await loaded()
		await model.submit(.exclude)
		model.beginReview(.add)
		model.clearSelection()
		await model.submit(.exclude)
		#expect(model.review?.movies.map(\.id) == [1, 2, 3])
		#expect(await transport.writes.isEmpty)
	}

	private func settings(for model: Discover.Model) async throws -> MovieAdd.Model {
		let form = MovieAdd.Model(session: model.session, movie: try #require(model.selected.first))
		await form.load()
		let roots = model.session.rootFolders
		await roots.refresh()
		form.root = roots.choice(for: try #require(roots.items?.first))
		form.profile = try #require(form.choices?.profiles.first)
		return form
	}

	@Test func exclusionDuringFolderValidationStopsAddWithoutReplay() async throws {
		let model = try await loaded()
		model.clearSelection()
		model.toggle(try #require(model.visible.first { $0.id == 1 }))
		let form = try await settings(for: model)
		model.beginReview(.add)
		await transport.excludeOnNextFolderRead(1)
		await model.submit(.add, settings: form)
		#expect(model.results[1] == .excluded)
		#expect(model.selected.isEmpty)
		#expect(model.session.additions[1] == nil)
		await model.checkPending()
		#expect(await transport.writes.isEmpty)
	}

	enum PreflightFailure { case exclusionUnavailable, rootReplaced }

	@Test(arguments: [PreflightFailure.exclusionUnavailable, .rootReplaced])
	func finalExclusionLookupFailureAllowsReviewedRetry(_ failure: PreflightFailure) async throws {
		let model = try await loaded()
		model.clearSelection()
		model.toggle(try #require(model.visible.first { $0.id == 1 }))
		let form = try await settings(for: model)
		model.beginReview(.add)
		await transport.onFinalCheck { [transport] in
			#expect(form.submitting)
			#expect(form.folder != nil)
			switch failure {
			case .exclusionUnavailable:
				throw URLError(.timedOut)
			case .rootReplaced:
				await transport.replaceRoot()
				await model.session.rootFolders.refresh()
				#expect(form.folder == nil)
			}
		}
		await model.submit(.add, settings: form)
		#expect(await transport.exclusionReads == 2)
		#expect(await transport.writes.isEmpty)
		#expect(model.session.additions[1] == nil)
		#expect(model.results[1] == .failed)
		#expect(model.problem == (failure == .rootReplaced ? .settings : .partial))
		#expect(model.actionable.map(\.id) == [1])
		#expect(model.ready && model.review == nil)

		let retry = try await settings(for: model)
		await model.submit(.add, settings: retry)
		#expect(await transport.writes.isEmpty)
		model.beginReview(.add)
		await model.submit(.add, settings: retry)
		#expect(await transport.writes == [1])
		#expect(model.results[1] == .owned)
		#expect(model.selected.isEmpty)
	}

	@Test func additionSkipsMovieExcludedAfterFirstWrite() async throws {
		let model = try await loaded()
		let form = try await settings(for: model)
		await transport.excludeAfterFirstWrite(2)
		await transport.own(3)
		model.beginReview(.add)
		await model.submit(.add, settings: form)
		#expect(await transport.writes == [1])
		#expect(model.results[2] == .excluded)
		#expect(model.results[3] == .owned)
		#expect(model.selected.isEmpty)
	}

	@Test func partialAddSkipsNewOwnerAndOnlyRetriesRejectedTitle() async throws {
		let model = try await loaded()
		let form = try await settings(for: model)
		await transport.own(3)
		model.beginReview(.add)
		await model.submit(.add, settings: form)
		#expect(model.selected.map(\.id) == [2])
		#expect(model.results[3] == .owned)
		#expect(model.results[2] == .failed)
		model.beginReview(.add)
		await model.submit(.add, settings: form)
		#expect(model.selected.isEmpty)
		#expect(await transport.writes == [1, 2, 2])
	}

	@Test func overlappingExclusionReviewsPostOnceAcrossModels() async throws {
		await transport.replaceFeed(with: #"[{"tmdbId":1,"title":"Harbor"}]"#)
		let first = try await loaded()
		let second = Discover.Model(session: first.session)
		await second.refresh()
		second.toggle(try #require(second.visible.first))
		first.beginReview(.exclude)
		second.beginReview(.exclude)
		try #require(second.review != nil)

		// Hold the empty snapshot until the other model has finished and released any reservation.
		await transport.excludeAfterFirstWrite(1)
		await transport.onFirstSnapshot { await second.submit(.exclude) }
		await first.submit(.exclude)

		#expect(second.review == nil)
		#expect(await transport.writes == [1])
		#expect(first.results[1] == .excluded)
		#expect(first.session.exclusions[1] == nil)
	}

	@Test func exclusionRechecksOwnershipAndLostReplyWithoutReplay() async throws {
		let model = try await loaded()
		await transport.own(2)
		model.beginReview(.exclude)
		await model.submit(.exclude)
		#expect(model.selected.map(\.id) == [3])
		#expect(model.results[1] == .excluded)
		#expect(model.results[2] == .owned)
		#expect(model.results[3] == .uncertain)
		model.beginReview(.exclude)
		await model.submit(.exclude)
		let reopened = Discover.Model(session: model.session)
		await reopened.refresh()
		#expect(reopened.results[3] == .uncertain)
		await transport.exclude(3)
		await reopened.checkPending()
		#expect(reopened.results[3] == .excluded)
		#expect(await transport.writes == [1, 3])
	}

	@Test func reopenedDiscoverChecksPendingAdditionEvenAfterItLeavesFeed() async throws {
		let model = try await loaded()
		model.clearSelection()
		model.toggle(try #require(model.visible.first { $0.id == 3 }))
		let form = try await settings(for: model)
		model.beginReview(.add)
		await model.submit(.add, settings: form)
		try #require(model.results[3] == .uncertain)

		await transport.replaceFeed(with: "[]")
		let reopened = Discover.Model(session: model.session)
		await reopened.refresh()
		#expect(reopened.picks?.isEmpty == true)
		#expect(reopened.pending)
		#expect(reopened.results[3] == .uncertain)
		await reopened.checkPending()
		#expect(reopened.pending)
		await transport.own(3)
		await reopened.checkPending()
		#expect(!reopened.pending)
		#expect(reopened.results[3] == .owned)
		#expect(model.session.additions[3] == nil)
		#expect(await transport.writes == [3])
	}

	@Test func pendingAddCannotBeExcludedOrReplayedWhileOtherFailuresAreRetried() async throws {
		let model = try await loaded()
		let form = try await settings(for: model)
		model.beginReview(.add)
		await model.submit(.add, settings: form)
		#expect(model.actionable.map(\.id) == [2])
		#expect(model.results[3] == .uncertain)
		model.beginReview(.add)
		await model.submit(.add, settings: form)
		model.beginReview(.exclude)
		await model.submit(.exclude)
		await transport.own(3)
		await model.checkPending()
		#expect(model.selected.isEmpty)
		#expect(model.results[3] == .owned)
		#expect(await transport.writes == [1, 2, 3, 2])
	}

	@Test func exclusionDuringReviewAndConnectionReplacementPreventWrites() async throws {
		let model = try await loaded()
		await transport.exclude(1)
		await transport.own(2)
		await transport.own(3)
		model.beginReview(.exclude)
		await model.submit(.exclude)
		#expect(model.selected.isEmpty)
		let second = try await loaded()
		second.beginReview(.exclude)
		second.session.invalidateForRemoval(removed: true)
		await second.submit(.exclude)
		#expect(await transport.writes.isEmpty)
	}
}
