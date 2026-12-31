import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor FranchiseTransport: RadarrTransport {
	private(set) var writes = 0
	private(set) var commands = 0
	private var offline = false
	func setOffline(_ value: Bool) { offline = value }
	private var lost = false
	private var monitored = false
	private var added = false
	private var emptyMembersKnown: Bool?
	private var bulkUpdated = false
	func useBulkFixture(known: Bool) { emptyMembersKnown = known }
	private var duringPreflight: (@Sendable () async -> Void)?
	func onPreflight(_ action: @escaping @Sendable () async -> Void) { duringPreflight = action }
	func loseReply() { lost = true }
	func publishPolicy() { monitored = true }

	private func bulkResponse(_ request: URLRequest, known: Bool) -> String {
		if request.httpMethod == "PUT" {
			writes += 1
			bulkUpdated = true
		}
		let members = known ? "[]" : "null"
		return #"""
			[{"id":9,"tmdbId":42,"movies":[{"tmdbId":1,"isExisting":true}]},
			{"id":10,"tmdbId":43,"movies":\#(members)}]
			"""#
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		var status = 200
		let body: String
		let item = #"""
			{"id":9,"tmdbId":42,"monitored":\#(monitored),"searchOnAdd":true,"tags":[],
			"qualityProfileId":2,"rootFolderPath":"/Films","minimumAvailability":"released","movies":[
			{"title":"Orbit","tmdbId":1,"isExisting":true},
			{"title":"Orbit","tmdbId":2,"isExisting":true},
			{"tmdbId":3,"status":"inCinemas","isExisting":\#(added),"isExcluded":false},
			{"tmdbId":4,"status":"released","isExcluded":true},
			{"tmdbId":5,"status":"announced","isExcluded":false},{}]}
			"""#
		switch url.lastPathComponent {
		case "status": return try await Probe(basePath: "").send(request)
		case "collection":
			if offline { throw URLError(.notConnectedToInternet) }
			if let emptyMembersKnown {
				body = bulkResponse(request, known: emptyMembersKnown)
			} else {
				body = "[\(item),{\"id\":10,\"tmdbId\":43}]"
			}
		case "command":
			commands += 1
			status = 201
			body = #"{"id":33,"status":"queued","name":"RefreshCollections"}"#
		case "33":
			#expect(request.httpMethod == "GET")
			added = monitored
			body = #"{"id":33,"status":"completed","name":"RefreshCollections"}"#
		case "movie":
			let extra = added ? #",{"id":83,"tmdbId":3,"hasFile":false}"# : ""
			switch url.query {
			case "tmdbId=3": body = "[]"
			case "tmdbId=2": body = #"[{"id":82,"tmdbId":2}]"#
			default:
				body = #"""
					[{"id":81,"tmdbId":1,"hasFile":true,"monitored":\#(bulkUpdated)},
					{"id":82,"tmdbId":2,"hasFile":false}\#(extra)]
					"""#
			}
		case "tmdb":
			#expect(url.query == "tmdbId=3")
			body = #"{"tmdbId":3,"title":"Orbit"}"#
		case "qualityprofile": body = #"[{"id":2,"name":"HD"}]"#
		case "tag": body = "[]"
		case "rootfolder":
			let action = duringPreflight
			duringPreflight = nil
			await action?()
			body = #"[{"id":1,"accessible":true,"path":"/Films"}]"#
		case "9":
			#expect(request.httpMethod == "PUT")
			writes += 1
			if lost { throw URLError(.timedOut) }
			monitored = true
			status = 202
			body = #"{"id":9,"tmdbId":42}"#
		default: throw RadarrError.invalidURL
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct CollectionTests {
	private let transport = FranchiseTransport()

	private func connected() async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let form = ConnectionForm.Model(session: session)
		form.address = "https://server.invalid"
		form.secret = UUID().uuidString
		await form.test()
		try #require(form.save())
		await session.collections.reload()
		return session
	}

	@Test func membershipAndNavigationUseMovieTMDBNotTitleOrCollectionID() async throws {
		let session = try await connected()
		let snapshot = try #require(session.collections.snapshot)
		let item = try #require(snapshot.collection(42))
		#expect(item.id == 9)
		#expect(snapshot.collection(43)?.movies == nil)
		let rows = snapshot.rows(item)
		#expect(rows.map(\.state) == [.owned, .missing, .notAdded, .excluded, .notAdded, .unknown])
		let route = CollectionMembers.Model(session: session)
		await route.open(2)
		#expect(route.destination == .detail(82))
		await route.open(3)
		guard case .add(let movie) = route.destination else { Issue.record("Expected add"); return }
		#expect(movie.tmdbId == 3)
	}

	@Test func queuedRefreshBlocksPolicyUntilCompletion() async throws {
		let session = try await connected()
		let store = session.collections
		let item = try #require(store.snapshot?.collection(42))
		var changes = CollectionChanges(item)
		changes.monitored = true
		let plan = CollectionPlan(items: [item], changes: changes)
		let jobs = session.commands
		await jobs.submit(.refreshCollections)
		let job = try #require(jobs.jobs[.refreshCollections])
		#expect(job.state == .queued)
		await store.save(plan)
		#expect(await transport.writes == 0)
		await jobs.reconcile(job)
		await store.reload()
		await store.save(plan)
		#expect(await transport.writes == 1)
	}

	@Test func policyPreflightBlocksConcurrentRefresh() async throws {
		let session = try await connected()
		let item = try #require(session.collections.snapshot?.collection(42))
		var changes = CollectionChanges(item)
		changes.monitored = true
		await transport.onPreflight { await session.commands.submit(.refreshCollections) }
		await session.collections.save(CollectionPlan(items: [item], changes: changes))
		#expect(await transport.commands == 0)
		#expect(await transport.writes == 1)
	}

	@Test func staleDataAndReplacedSessionBlockEdits() async throws {
		let session = try await connected()
		let store = session.collections
		let item = try #require(store.snapshot?.collection(42))
		var changes = CollectionChanges(item)
		changes.monitored = true
		let plan = CollectionPlan(items: [item], changes: changes)
		await transport.setOffline(true)
		await store.reload()
		#expect(store.stale)
		#expect(store.snapshot?.collection(42)?.id == 9)
		await transport.setOffline(false)
		await store.save(plan)
		await store.reload()
		#expect(!store.stale)
		session.invalidateForRemoval(removed: true)
		await store.save(plan)
		#expect(store.snapshot == nil)
		#expect(await transport.writes == 0)
	}

	@Test(arguments: [true, false]) func previewAndReconciliation(_ lost: Bool) async throws {
		let session = try await connected()
		let store = session.collections
		let snapshot = try #require(store.snapshot)
		let item = try #require(snapshot.collection(42))
		var changes = CollectionChanges(item)
		changes.monitored = true
		let plan = CollectionPlan(items: [item], changes: changes)
		#expect(snapshot.candidates(plan).map(\.tmdb) == [3])
		#expect(snapshot.candidates(plan).first?.search == true)
		if lost { await transport.loseReply() }
		await store.save(plan)
		if lost {
			#expect(store.pending != nil)
			await store.save(plan)
			await transport.publishPolicy()
			await store.reload()
		}
		#expect(store.pending == nil)
		#expect(await transport.writes == 1)
		#expect(!store.bulkRefreshNotice)
		#expect(store.snapshot?.collection(42)?.monitored == true)
		#expect(store.snapshot?.library[3] == nil)
		#expect(await transport.commands == 0)

		let jobs = session.commands
		let before = jobs.refreshID
		await jobs.submit(.refreshCollections)
		await jobs.submit(.refreshCollections)
		let job = try #require(jobs.jobs[.refreshCollections])
		#expect(jobs.searchJobs.isEmpty)
		await jobs.reconcile(job)
		#expect(jobs.refreshID != before)
		#expect(await transport.commands == 1)
		await store.reload()
		let updated = try #require(store.snapshot)
		#expect(updated.library[3]?.id == 83)
		#expect(updated.rows(item).first { $0.tmdb == 3 }?.state == .missing)
		#expect(updated.candidates(plan).isEmpty)
	}

	@Test(arguments: [true, false]) func bulkMonitoringConfirmsEmptyButNotAbsentMembers(_ known: Bool) async throws {
		await transport.useBulkFixture(known: known)
		let session = try await connected()
		let store = session.collections
		let items = try #require(store.snapshot?.items)
		let plan = CollectionPlan(items: items, changes: .init(monitorMovies: true))
		await store.save(plan)
		#expect(await transport.writes == 1)
		#expect(store.snapshot?.library[1]?.monitored == true)
		#expect((store.pending == nil) == known)
		#expect(store.bulkRefreshNotice == known)
		#expect(await transport.commands == 0)
	}

	@Test func bulkPreviewIncludesOtherMonitoredCollectionsAndKeepsTheirSearchSetting() async throws {
		let data = Data(#"""
			[{"id":9,"tmdbId":42,"monitored":false,"movies":[{"tmdbId":1,"status":"released","isExcluded":false}]},
			 {"id":10,"tmdbId":43,"movies":null},
			 {"id":11,"tmdbId":44,"monitored":true,"searchOnAdd":true,
			 "movies":[{"tmdbId":4,"status":"released","isExcluded":false}]}]
			"""#.utf8)
		let items = try JSONDecoder().decode([MovieCollection].self, from: data)
		let snapshot = CollectionSnapshot(items: items, library: [:])
		let plan = CollectionPlan(items: Array(items.prefix(2)), changes: .init(monitored: true, searchOnAdd: false))
		#expect(snapshot.candidates(plan).map(\.id) == [1, 4])
		#expect(snapshot.candidates(plan).map(\.search) == [false, true])
	}
}
