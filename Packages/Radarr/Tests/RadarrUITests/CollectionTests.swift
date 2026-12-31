import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor FranchiseTransport: RadarrTransport {
	nonisolated let credential = UUID().uuidString
	private(set) var writes = 0
	private(set) var commands = 0
	private var offline = false
	func setOffline(_ value: Bool) { offline = value }
	private var lost = false
	private var monitored = false
	private var policyTags: [Int] = []
	private var added = false
	private var emptyMembersKnown: Bool?
	private var bulkUpdated = false
	private var thirdMembers: String?
	func includeThirdCollection(known: Bool, empty: Bool = false) {
		thirdMembers = known ? (empty ? "[]" : thirdMovie) : "null"
	}
	private var memberID = 81
	func replaceMember() { memberID = 91 }
	private var delayed = false
	func delayConfirmation() { delayed = true }
	private var adding = false
	func addDuringBulk() { adding = true }
	private(set) var movieWrites: [Int] = []
	private var duringEdit: (@Sendable () async -> Void)?
	func onEdit(_ action: @escaping @Sendable () async -> Void) { duringEdit = action }
	func useBulkFixture(known: Bool) { emptyMembersKnown = known }
	private var duringPreflight: (@Sendable () async -> Void)?
	func onPreflight(_ action: @escaping @Sendable () async -> Void) { duringPreflight = action }
	func loseReply() { lost = true }
	func publishPolicy() { monitored = true }
	private var collectionRead: (@Sendable () async -> Void)?
	func onCollectionRead(_ action: @escaping @Sendable () async -> Void) { collectionRead = action }
	private var refreshFixture: String?
	private var rootID = 1
	private var profile = #"[{"id":2,"name":"HD","items":[{"allowed":true}]}]"#
	private var tag = #"[{"id":5,"label":"Orbit","category":1}]"#
	func changeOption(_ field: String) {
		switch field {
		case "rootID": rootID = 2
		case "name": profile = profile.replacingOccurrences(of: "HD", with: "SD")
		case "label": tag = tag.replacingOccurrences(of: "Orbit", with: "Moon")
		case "items": profile = profile.replacingOccurrences(of: "true", with: "false")
		default: tag = tag.replacingOccurrences(of: "category\":1", with: "category\":2")
		}
	}
	func restorePolicyFixture() { refreshFixture = nil }
	func useRefreshFixture(search: String = "true", candidate: Int = 3, known: Bool = true, missing: Int = 1) {
		let members = #"[{"tmdbId":\#(candidate),"status":"released","isExcluded":false,"isExisting":false}]"#
		refreshFixture = #"""
			[{"id":9,"tmdbId":42,"monitored":true,"searchOnAdd":\#(search),"movies":\#(known ? members : "null"),
			"qualityProfileId":2,"rootFolderPath":"/Films","minimumAvailability":"released","tags":[5],
			"missingMovies":\#(missing)}]
			"""#
	}

	private var bulkSearch = false
	private func bulkResponse(_ request: URLRequest, known: Bool) throws -> String {
		if request.httpMethod == "PUT" {
			writes += 1
			let data = try #require(request.httpBody)
			let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
			#expect(payload["collectionIds"] as? [Int] == [81, 82])
			bulkSearch = payload["searchOnAdd"] as? Bool ?? false
			bulkUpdated = !delayed
			added = adding
		}
		let members = adding ? thirdMovie : (known ? "[]" : "null")
		let policy = #"""
			"monitored":\#(adding),"searchOnAdd":\#(bulkSearch),"qualityProfileId":2,"tags":[],
			"rootFolderPath":"/Films","minimumAvailability":"released"
			"""#
		var third = ""
		if let thirdMembers, request.httpMethod == "GET" {
			third = #"""
				,{"id":83,"tmdbId":83,"monitored":true,"searchOnAdd":false,"qualityProfileId":2,"tags":[5],
				"rootFolderPath":"/Films","minimumAvailability":"released","movies":\#(thirdMembers)}
				"""#
		}
		return #"""
			[{"id":82,"tmdbId":81,\#(policy),"movies":[{"tmdbId":1,"title":"Orbit","year":2024,"isExisting":true}]},
			{"id":81,"tmdbId":82,\#(policy),"movies":\#(members)}\#(third)]
			"""#
	}

	private var thirdMovie: String {
		#"[{"tmdbId":3,"isExisting":\#(added),"isExcluded":false,"status":"released"}]"#
	}

	private func edit(_ request: URLRequest) async throws -> String {
		let data = try #require(request.httpBody)
		let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
		let id = try #require((payload["movieIds"] as? [Int])?.first)
		movieWrites.append(id)
		let action = duringEdit
		duringEdit = nil
		await action?()
		return #"[{"id":\#(id),"monitored":true}]"#
	}

	private var item: String {
		#"""
			{"id":9,"tmdbId":42,"monitored":\#(monitored),"searchOnAdd":true,"tags":\#(policyTags),
			"qualityProfileId":2,"rootFolderPath":"/Films","minimumAvailability":"released","movies":[
			{"title":"Orbit","tmdbId":1,"isExisting":true},
			{"title":"Orbit","tmdbId":2,"isExisting":true},
			{"tmdbId":3,"status":"inCinemas","isExisting":\#(added),"isExcluded":false},
			{"tmdbId":4,"status":"released","isExcluded":true},
			{"tmdbId":5,"status":"announced","isExcluded":false},{}]}
			"""#
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if request.value(forHTTPHeaderField: "X-Api-Key") != credential {
			Issue.record("Collection request used a different installation’s credential")
		}
		var status = 200
		let body: String
		switch url.lastPathComponent {
		case "status": return try await Probe(basePath: "").send(request)
		case "collection":
			let action = collectionRead
			collectionRead = nil
			await action?()
			if offline { throw URLError(.notConnectedToInternet) }
			if let emptyMembersKnown {
				body = try bulkResponse(request, known: emptyMembersKnown)
			} else {
				body = refreshFixture ?? "[\(item),{\"id\":10,\"tmdbId\":43}]"
			}
		case "command":
			commands += 1
			status = 201
			body = #"{"id":33,"status":"queued","name":"RefreshCollections"}"#
		case "33":
			#expect(request.httpMethod == "GET")
			added = monitored
			body = #"{"id":33,"status":"completed","name":"RefreshCollections"}"#
		case "81", "82": body = #"{"id":\#(url.lastPathComponent),"monitored":false}"#
		case "editor": body = try await edit(request)
		case "movie":
			let extra = added ? #",{"id":83,"tmdbId":3,"hasFile":false,"monitored":true}"# : ""
			let existing = adding ? !bulkUpdated : bulkUpdated
			switch url.query {
			case "tmdbId=3": body = "[]"
			case "tmdbId=2": body = #"[{"id":82,"tmdbId":2}]"#
			default:
				body = #"""
					[{"id":\#(memberID),"tmdbId":1,"hasFile":true,"monitored":\#(existing)},
					{"id":82,"tmdbId":2,"hasFile":false}\#(extra)]
					"""#
			}
		case "tmdb":
			#expect(url.query == "tmdbId=3")
			body = #"{"tmdbId":3,"title":"Orbit"}"#
		case "qualityprofile": body = profile
		case "tag": body = tag
		case "rootfolder":
			let action = duringPreflight
			duringPreflight = nil
			await action?()
			body = #"[{"id":\#(rootID),"accessible":true,"path":"/Films"}]"#
		case "9":
			#expect(request.httpMethod == "PUT")
			writes += 1
			if lost { throw URLError(.timedOut) }
			let data = try #require(request.httpBody)
			let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
			policyTags = try #require(payload["tags"] as? [Int])
			monitored = try #require(payload["monitored"] as? Bool)
			refreshFixture = nil
			status = 202
			body = #"{"id":9,"tmdbId":42}"#
		default: throw RadarrError.invalidURL
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

private extension CollectionsScreen.Model {
	func save(_ plan: CollectionPlan) async {
		guard let snapshot else { Issue.record("Missing review snapshot"); return }
		guard let options = try? await loadOptions() else { Issue.record("Missing review options"); return }
		await save(review(plan, in: snapshot, options: options))
	}
}

@Suite @MainActor struct CollectionTests {
	private let transport = FranchiseTransport()

	private func connected(using fixture: FranchiseTransport? = nil) async throws -> RadarrSession {
		let transport = fixture ?? self.transport
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: transport)
		let form = ConnectionForm.Model(session: session)
		form.address = "https://server.invalid"
		form.secret = transport.credential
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
		await transport.useRefreshFixture()
		await store.reload()
		let approval = try #require(await store.reviewRefresh())
		await store.refresh(approval)
		await transport.restorePolicyFixture()
		await store.reload()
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
		await transport.useRefreshFixture()
		let session = try await connected()
		let item = try #require(session.collections.snapshot?.collection(42))
		var changes = CollectionChanges(item)
		changes.monitored = false
		let store = session.collections
		let refresh = try #require(await store.reviewRefresh())
		let plan = CollectionPlan(items: [item], changes: changes)
		let options = try await store.loadOptions()
		let review = store.review(plan, in: try #require(store.snapshot), options: options)
		await transport.onPreflight { await store.refresh(refresh) }
		await store.save(review)
		#expect(await transport.commands == 0)
		#expect(await transport.writes == 1)
		#expect(store.pending == nil)
	}

	@Test func staleDataAndReplacedSessionBlockEdits() async throws {
		let session = try await connected()
		let store = session.collections
		let item = try #require(store.snapshot?.collection(42))
		var changes = CollectionChanges(item)
		changes.monitored = true
		let plan = CollectionPlan(items: [item], changes: changes)
		let options = try await store.loadOptions()
		let review = store.review(plan, in: try #require(store.snapshot), options: options)
		await transport.setOffline(true)
		await store.reload()
		#expect(store.stale)
		#expect(store.snapshot?.collection(42)?.id == 9)
		await transport.setOffline(false)
		await store.save(review)
		await store.reload()
		#expect(!store.stale)
		session.invalidateForRemoval(removed: true)
		await store.save(review)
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
		await transport.useRefreshFixture()
		await store.reload()
		let approval = try #require(await store.reviewRefresh())
		await store.refresh(approval)
		await store.refresh(approval)
		await transport.restorePolicyFixture()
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

	@Test(arguments: [true, false]) func bulkMonitoringRequiresKnownMembers(_ known: Bool) async throws {
		await transport.useBulkFixture(known: known)
		let session = try await connected()
		let store = session.collections
		let items = try #require(store.snapshot?.items)
		let plan = CollectionPlan(items: items, changes: .init(monitorMovies: true))
		await store.save(plan)
		#expect(await transport.writes == (known ? 1 : 0))
		#expect(store.snapshot?.library[1]?.monitored == known)
		#expect(store.pending == nil)
		#expect(session.edits.saving.isEmpty)
		#expect(store.bulkRefreshNotice == known)
		#expect(await transport.commands == 0)
		if !known { #expect(store.problem == .incomplete) }
	}
}

extension CollectionTests {
	@Test(arguments: [RadarrEvent.movie, .collection])
	func activityDuringOptionsReadInvalidatesRefreshReview(_ event: RadarrEvent) async throws {
		await transport.useRefreshFixture()
		let session = try await connected()
		let store = session.collections
		await transport.onPreflight { await session.recordActivity(event) }
		#expect(await store.reviewRefresh() == nil)
		#expect(store.problem == .refreshChanged)
		await session.commands.submit(.refreshCollections)
		#expect(await transport.commands == 0)
		let fresh = try #require(await store.reviewRefresh())
		await store.refresh(fresh)
		#expect(await transport.commands == 1)
	}

	enum ActivityTiming: CaseIterable, Sendable { case afterReview, preflight, credentials }

	@Test(arguments: ActivityTiming.allCases, [RadarrEvent.movie, .collection])
	func activityInvalidatesRefreshBeforeDispatch(_ timing: ActivityTiming, _ event: RadarrEvent) async throws {
		await transport.useRefreshFixture()
		let session = try await connected()
		let store = session.collections
		let approval = try #require(await store.reviewRefresh())
		defer { session.mutationCredentialWait = nil }
		switch timing {
		case .afterReview: session.recordActivity(event)
		case .preflight: await transport.onCollectionRead { await session.recordActivity(event) }
		case .credentials: session.mutationCredentialWait = { await session.recordActivity(event) }
		}
		await store.refresh(approval)
		#expect(store.problem == .refreshChanged)
		#expect(session.commands.jobs[.refreshCollections] == nil)
		session.mutationCredentialWait = nil
		await store.refresh(approval)
		await session.commands.submit(.refreshCollections)
		#expect(await transport.commands == 0)
		let fresh = try #require(await store.reviewRefresh())
		await store.refresh(fresh)
		#expect(await transport.commands == 1)
	}

	@Test(arguments: ActivityTiming.allCases, [RadarrEvent.movie, .collection])
	func activityInvalidatesApprovalBeforeDispatch(_ timing: ActivityTiming, _ event: RadarrEvent) async throws {
		await transport.useBulkFixture(known: true)
		let session = try await connected()
		let store = session.collections
		let snapshot = try #require(store.snapshot)
		let plan = CollectionPlan(items: snapshot.items, changes: .init(monitorMovies: true))
		let review = store.review(plan, in: snapshot, options: try await store.loadOptions())
		defer { session.mutationCredentialWait = nil }
		switch timing {
		case .afterReview: session.recordActivity(event)
		case .preflight: await transport.onPreflight { await session.recordActivity(event) }
		case .credentials: session.mutationCredentialWait = { await session.recordActivity(event) }
		}
		await store.save(review)
		#expect(session.collectionActivity != review.activity)
		if event == .collection { #expect(session.activityRevision == review.activity?.shared) }
		#expect(await transport.writes == 0)
		#expect(await transport.movieWrites.isEmpty)
		#expect(store.problem == .changed)
		#expect(store.pending == nil)
		#expect(session.edits.saving.isEmpty)
		session.mutationCredentialWait = nil
		let refreshed = try #require(store.snapshot)
		await store.save(store.review(plan, in: refreshed, options: try await store.loadOptions()))
		#expect(await transport.writes == 1)
	}

	@Test(arguments: ["items", "category", "rootID"])
	func refreshRechecksInheritedMetadata(_ field: String) async throws {
		await transport.useRefreshFixture()
		let session = try await connected()
		let store = session.collections
		let approval = try #require(await store.reviewRefresh())
		await transport.changeOption(field)
		await store.refresh(approval)
		#expect(store.problem == .refreshChanged)
		#expect(await transport.commands == 0)
		#expect(await transport.writes == 0)
		let fresh = try #require(await store.reviewRefresh())
		await store.refresh(fresh)
		#expect(await transport.commands == 1)
	}

	@Test(arguments: ["items", "category", "rootID"])
	func bulkRechecksUnselectedInheritedMetadata(_ field: String) async throws {
		await transport.useBulkFixture(known: true)
		await transport.includeThirdCollection(known: true)
		let session = try await connected()
		let store = session.collections
		let snapshot = try #require(store.snapshot)
		let plan = CollectionPlan(items: Array(snapshot.items.prefix(2)), changes: .init(searchOnAdd: true))
		let options = try await store.loadOptions()
		let review = store.review(plan, in: snapshot, options: options)
		await transport.changeOption(field)
		await store.save(review)
		#expect(store.problem == .optionsChanged)
		#expect(await transport.commands == 0)
		#expect(await transport.writes == 0)
		#expect(store.pending == nil)
		let updated = try await store.loadOptions()
		await store.save(store.review(review.plan, in: snapshot, options: updated))
		#expect(await transport.writes == 1)
		#expect(store.pending == nil)
		#expect(store.bulkRefreshNotice)
		#expect(store.snapshot?.items.map(\.searchOnAdd) == [true, true, false])
	}

	@Test(arguments: ["selected", "unselected", "preflight"])
	func bulkRequiresCompletePostEditScope(_ unknown: String) async throws {
		await transport.useBulkFixture(known: unknown != "selected")
		await transport.includeThirdCollection(known: unknown != "unselected", empty: true)
		let session = try await connected()
		let store = session.collections
		let snapshot = try #require(store.snapshot)
		let changes = CollectionChanges(monitored: true, searchOnAdd: true)
		let plan = CollectionPlan(items: Array(snapshot.items.prefix(2)), changes: changes)
		let options = try await store.loadOptions()
		let review = store.review(plan, in: snapshot, options: options)
		if unknown == "preflight" { await transport.includeThirdCollection(known: false) }
		await store.save(review)
		#expect(store.problem == .refreshChanged)
		#expect(await transport.writes == 0)
		#expect(store.pending == nil)
	}

	@Test(arguments: ["search", "candidate", "unknown members", "unknown search", "unknown partial"])
	func refreshRequiresFreshApproval(_ change: String) async throws {
		await transport.useRefreshFixture(search: "false")
		let session = try await connected()
		let store = session.collections
		let approval = try #require(await store.reviewRefresh())
		#expect(approval.snapshot.candidates().first?.search == false)
		switch change {
		case "search": await transport.useRefreshFixture()
		case "candidate": await transport.useRefreshFixture(search: "false", candidate: 7)
		case "unknown members": await transport.useRefreshFixture(search: "false", known: false)
		case "unknown partial": await transport.useRefreshFixture(search: "false", missing: 2)
		default: await transport.useRefreshFixture(search: "null")
		}
		await store.refresh(approval)
		#expect(store.problem == .refreshChanged)
		#expect(session.commands.jobs[.refreshCollections] == nil)
		if change.hasPrefix("unknown") { #expect(await store.reviewRefresh() == nil) }
		await transport.useRefreshFixture(search: "false")
		await store.reload()
		await store.refresh(approval)
		await session.commands.submit(.refreshCollections)
		#expect(await transport.commands == 0)
		let fresh = try #require(await store.reviewRefresh())
		await store.refresh(fresh)
		#expect(await transport.commands == 1)
	}

	@Test func unconfirmedKnownMembersBlockCompetingWritesUntilDismissed() async throws {
		await transport.useBulkFixture(known: true)
		await transport.delayConfirmation()
		let session = try await connected()
		let store = session.collections
		let snapshot = try #require(store.snapshot)
		let plan = CollectionPlan(items: snapshot.items, changes: .init(monitorMovies: true))
		let review = store.review(plan, in: snapshot, options: try await store.loadOptions())
		#expect(review.existingMovies == ["Orbit (2024) · TMDB 1 · Radarr 81"])
		await store.save(review)
		#expect(store.pending != nil)
		#expect(session.edits.saving == [81])
		await session.edits.save(81, change: .monitored(true))
		#expect(await transport.movieWrites.isEmpty)
		#expect(await transport.writes == 1)
		store.dismissPending()
		await session.edits.save(81, change: .monitored(true))
		#expect(await transport.movieWrites == [81])
	}

	@Test(arguments: [true, false]) func replacementAfterReviewCannotReceiveMonitoring(_ reload: Bool) async throws {
		await transport.useBulkFixture(known: true)
		let session = try await connected()
		let store = session.collections
		let snapshot = try #require(store.snapshot)
		let plan = CollectionPlan(items: snapshot.items, changes: .init(monitorMovies: true))
		let review = store.review(plan, in: snapshot, options: try await store.loadOptions())
		await transport.replaceMember()
		if reload { await store.reload() }
		await store.save(review)
		#expect(store.snapshot?.library[1]?.id == 91)
		#expect(store.problem == .changed)
		#expect(store.pending == nil)
		#expect(session.edits.saving.isEmpty)
		#expect(await transport.writes == 0)
		#expect(await transport.movieWrites.isEmpty)
	}

	@Test func additionsDoNotExpandBulkMonitoringTargets() async throws {
		await transport.useBulkFixture(known: true)
		await transport.addDuringBulk()
		let session = try await connected()
		let store = session.collections
		let items = try #require(store.snapshot?.items)
		await store.save(CollectionPlan(items: items, changes: .init(monitorMovies: false)))
		#expect(await transport.writes == 1)
		#expect(store.snapshot?.library[1]?.monitored == false)
		#expect(store.snapshot?.library[3]?.monitored == true)
		#expect(store.pending == nil)
		#expect(store.bulkRefreshNotice)
	}

	@Test func collectionPreflightReservesOnlyItsMoviesInItsOwnSession() async throws {
		await transport.useBulkFixture(known: true)
		let session = try await connected()
		let other = FranchiseTransport()
		await other.useBulkFixture(known: true)
		let second = try await connected(using: other)
		let items = try #require(session.collections.snapshot?.items)
		let plan = CollectionPlan(items: items, changes: .init(monitorMovies: true))
		let otherItems = try #require(second.collections.snapshot?.items)
		let otherPlan = CollectionPlan(items: otherItems, changes: .init(monitorMovies: true))
		let options = try await session.collections.loadOptions()
		let review = session.collections.review(plan, in: try #require(session.collections.snapshot), options: options)
		let first = transport
		await transport.onPreflight {
			await session.edits.save(81, change: .monitored(true))
			await session.edits.save(82, change: .monitored(true))
			await second.collections.save(otherPlan)
			#expect(await first.writes == 0)
			#expect(await other.writes == 1)
		}
		await session.collections.save(review)
		#expect(await transport.movieWrites == [82])
		#expect(await transport.writes == 1)
		#expect(await other.writes == 1)
		#expect(await other.movieWrites.isEmpty)
		#expect(session.edits.saving.isEmpty)
		#expect(second.edits.saving.isEmpty)
	}

	@Test func movieWriterBlocksOverlappingCollectionUntilReleased() async throws {
		await transport.useBulkFixture(known: true)
		let session = try await connected()
		let items = try #require(session.collections.snapshot?.items)
		let plan = CollectionPlan(items: items, changes: .init(monitorMovies: true))
		await transport.onEdit { await session.collections.save(plan) }
		await session.edits.save(81, change: .monitored(true))
		#expect(await transport.movieWrites == [81])
		#expect(await transport.writes == 0)
		await session.collections.save(plan)
		#expect(await transport.writes == 1)
	}

	@Test func lookupFailurePreservesActiveDetail() async throws {
		let session = try await connected()
		let route = CollectionMembers.Model(session: session)
		await route.open(2)
		await route.open(99)
		#expect(route.problem == .unavailable)
		route.problem = nil
		#expect(route.destination == .detail(82))
	}

	@Test(arguments: ["name", "label", "items", "category"])
	func changedOptionsRetainDraftWithoutWriting(_ field: String) async throws {
		let session = try await connected()
		let store = session.collections
		let snapshot = try #require(store.snapshot)
		let item = try #require(snapshot.collection(42))
		var changes = CollectionChanges(item)
		changes.tags = [5]
		changes.monitored = true
		let options = try await store.loadOptions()
		let plan = CollectionPlan(items: [item], changes: changes)
		let review = store.review(plan, in: snapshot, options: options)
		await transport.changeOption(field)
		await store.save(review)
		#expect(store.problem == .optionsChanged)
		#expect(store.pending == nil)
		#expect(await transport.writes == 0)
		let updated = try await store.loadOptions()
		await store.save(store.review(review.plan, in: snapshot, options: updated))
		#expect(await transport.writes == 1)
		#expect(store.pending == nil)
		#expect(store.snapshot?.collection(42)?.tags == [5])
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
