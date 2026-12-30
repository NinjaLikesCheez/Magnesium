import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor DiscoverTransport: RadarrTransport {
	private(set) var writes: [Int] = []
	private var owned = Set<Int>()
	private var excluded = Set<Int>()
	private var unavailable = false
	func own(_ id: Int) { owned.insert(id) }
	func exclude(_ id: Int) { excluded.insert(id) }
	func failFeed() { unavailable = true }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		let body: String
		var status = 200
		switch url.lastPathComponent {
		case "status": return try await Probe().send(request)
		case "rootfolder": body = #"[{"id":1,"path":"/Movies","accessible":true}]"#
		case "qualityprofile": body = #"[{"id":2,"name":"HD"}]"#
		case "tag": body = "[]"
		case "paged":
			let records = excluded.map { #"{"id":\#($0),"tmdbId":\#($0)}"# }.joined(separator: ",")
			body = #"{"page":1,"pageSize":250,"totalRecords":\#(excluded.count),"records":[\#(records)]}"#
		case "movie" where url.path.hasSuffix("/importlist/movie"):
			if unavailable { throw URLError(.cancelled) }
			body = """
				[{"tmdbId":1,"title":"Harbor","isRecommendation":true},
				 {"tmdbId":1,"isTrending":true}, {"tmdbId":2,"title":"Pier","isPopular":true},
				 {"tmdbId":3,"title":"Island","isPopular":true},
				 {"tmdbId":4,"isExcluded":true}, {"tmdbId":5,"isExisting":true}]
				"""
		case "movie" where request.httpMethod == "GET":
			let id = try #require(Int(url.query?.dropFirst("tmdbId=".count) ?? ""))
			body = owned.contains(id) ? #"[{"id":91,"tmdbId":\#(id)}]"# : "[]"
		case "movie", "exclusions":
			let data = try #require(request.httpBody)
			let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
			let id = try #require(fields["tmdbId"] as? Int)
			writes.append(id)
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
		await model.submit(.exclude)
		#expect(await transport.writes.isEmpty)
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

	@Test func partialAddSkipsNewOwnerAndOnlyRetriesRejectedTitle() async throws {
		let model = try await loaded()
		let form = MovieAdd.Model(session: model.session, movie: try #require(model.selected.first))
		await form.load()
		let roots = model.session.rootFolders
		await roots.refresh()
		form.root = roots.choice(for: try #require(roots.items?.first))
		form.profile = try #require(form.choices?.profiles.first)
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

	@Test func pendingAddCannotBeExcludedOrReplayedWhileOtherFailuresAreRetried() async throws {
		let model = try await loaded()
		let form = MovieAdd.Model(session: model.session, movie: try #require(model.selected.first))
		await form.load()
		let roots = model.session.rootFolders
		await roots.refresh()
		form.root = roots.choice(for: try #require(roots.items?.first))
		form.profile = try #require(form.choices?.profiles.first)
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
