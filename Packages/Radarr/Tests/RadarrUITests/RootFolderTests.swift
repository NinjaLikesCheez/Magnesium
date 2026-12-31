import Common
import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor FolderSpy: RadarrTransport {
	private var replies: [(Int, String)]
	private(set) var calls: [String] = []

	init(_ replies: [(Int, String)]) { self.replies = replies }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		calls.append("\(request.httpMethod ?? "") \(url.lastPathComponent)")
		try #require(!replies.isEmpty)
		let (code, body) = replies.removeFirst()
		if code == 0 { throw URLError(.timedOut) }
		let response = try #require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), response)
	}
}

@Suite @MainActor struct RootFolderTests {
	private let list = #"[{"id":7,"path":"/Films","accessible":true,"freeSpace":0}]"#
	private let folder = #"{"type":"folder"}"#

	private func configured(_ spy: FolderSpy) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: InMemoryKeychain(), transport: spy)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return session
	}

	@Test(arguments: ["[]", #"[{"id":7,"path":"/Films","accessible":false}]"#,
		#"[{"id":7,"path":"/Other","accessible":true}]"#])
	func removedOrChangedDuringMovieAdd(_ next: String) async throws {
		let session = try await configured(FolderSpy([(200, list), (200, next)]))
		let roots = session.rootFolders
		await roots.refresh()
		let root = try #require(roots.items?.first)
		#expect(root.freeSpace == 0)
		let choice = try #require(roots.choice(for: root))
		#expect(roots.resolve(choice)?.path == "/Films")
		#expect(await roots.validate(choice) == nil)
		#expect(roots.resolve(choice) == nil)
	}

	@Test func inaccessibleShareAndForeignSelectionAreNotSelectable() async throws {
		let share = #"[{"id":8,"path":"\\\\store\\share","accessible":false,"freeSpace":null}]"#
		let first = try await configured(FolderSpy([(200, list), (200, share)]))
		let second = try await configured(FolderSpy([(200, list)]))
		await first.rootFolders.refresh()
		await second.rootFolders.refresh()
		let root = try #require(first.rootFolders.items?.first)
		let choice = try #require(first.rootFolders.choice(for: root))
		#expect(second.rootFolders.resolve(choice) == nil)
		await first.rootFolders.refresh()
		let offline = try #require(first.rootFolders.items?.first)
		#expect(offline.freeSpace == nil)
		#expect(first.rootFolders.choice(for: offline) == nil)
		first.invalidateForRemoval(removed: true)
		#expect(first.rootFolders.items == nil)
	}

	@Test(arguments: [true, false])
	func editedDraftHidesNavigationEvenForLateListings(_ editBeforeResponse: Bool) async throws {
		let listing = #"{"parent":"/","directories":[{"type":"folder","path":"/Café/Child"}]}"#
		let session = try await configured(FolderSpy([(200, listing)]))
		var browser = RootFolders.BrowserState()
		browser.browse("/Café")
		let request = browser.request
		let result = try await session.rootFolders.folders(at: browser.path)
		if editBeforeResponse { browser.draft = "/Cafe\u{301}" }
		browser.finish(result, for: request)
		if !editBeforeResponse {
			#expect(browser.listing != nil)
			browser.draft = "/Cafe\u{301}"
		}
		#expect(browser.listing == nil)
		browser.draft = "/Café"
		#expect(browser.listing?.parent == "/")
		#expect(browser.listing?.directories.first?.path == "/Café/Child")
		browser.browse("/Other")
		browser.finish(result, for: request)
		#expect(browser.listing == nil)
		#expect(browser.loading)
	}

	@Test func preflight404DoesNotStartAnAdd() async throws {
		let spy = FolderSpy([(200, "[]"), (404, "")])
		let session = try await configured(spy)
		await session.rootFolders.refresh()
		await session.rootFolders.add("/Films")
		#expect(session.rootFolders.problem == .unsupported)
		#expect(session.rootFolders.ready)
		#expect(await spy.calls == ["GET rootfolder", "GET type"])
	}

	@Test(arguments: [0, 404])
	func lostAddReplyReconcilesWithoutAnotherPost(_ status: Int) async throws {
		let spy = FolderSpy([(200, "[]"), (200, folder), (status, ""), (200, list)])
		let session = try await configured(spy)
		defer { withExtendedLifetime(session) {} }
		let roots = session.rootFolders
		await roots.refresh()
		await roots.add("/Films")
		#expect(roots.items?.first?.id == 7)
		#expect(roots.problem == nil)
		#expect(await spy.calls == ["GET rootfolder", "GET type", "POST rootfolder", "GET rootfolder"])
	}

	@Test(arguments: [201, 404])
	func mismatchedReadBackNeedsReviewNotAnAutomaticRetry(_ status: Int) async throws {
		let spy = FolderSpy([(200, "[]"), (200, folder), (status, "{}"), (200, list)])
		let session = try await configured(spy)
		defer { withExtendedLifetime(session) {} }
		let roots = session.rootFolders
		await roots.refresh()
		await roots.add("/films")
		#expect(roots.problem == .uncertain)
		roots.problem = nil
		await roots.add("/films")
		#expect(!roots.ready)
		#expect(await spy.calls == ["GET rootfolder", "GET type", "POST rootfolder", "GET rootfolder"])
		roots.acknowledge()
		#expect(roots.ready)
	}

	@Test func acceptedAddUsesRadarrPathAfterTrailingSeparatorRemoval() async throws {
		let added = #"{"id":7,"path":"/Films","accessible":true}"#
		let spy = FolderSpy([(200, "[]"), (200, folder), (201, added), (200, list)])
		let session = try await configured(spy)
		await session.rootFolders.refresh()
		await session.rootFolders.add("/Films/")
		#expect(session.rootFolders.ready)
		#expect(session.rootFolders.problem == nil)
		#expect(session.rootFolders.items?.first?.path == "/Films")
		#expect(await spy.calls == ["GET rootfolder", "GET type", "POST rootfolder", "GET rootfolder"])
	}

	@Test(arguments: ["[]", #"[{"id":8,"path":"/Films","accessible":true}]"#,
		#"[{"id":7,"path":"/films","accessible":true}]"#])
	func acceptedAddRequiresReturnedIDAndExactPath(_ stale: String) async throws {
		let added = #"{"id":7,"path":"/Films","accessible":true}"#
		let spy = FolderSpy([(200, "[]"), (200, folder), (201, added), (200, stale), (200, list)])
		let session = try await configured(spy)
		defer { withExtendedLifetime(session) {} }
		let roots = session.rootFolders
		await roots.refresh()
		await roots.add("/Films")
		#expect(roots.problem == .uncertain)
		#expect(roots.stale)
		roots.acknowledge()
		#expect(roots.unresolved)
		#expect(!roots.ready)
		await roots.add("/Films")
		await roots.refresh()
		#expect(roots.ready)
		#expect(roots.problem == nil)
		#expect(await spy.calls == ["GET rootfolder", "GET type", "POST rootfolder", "GET rootfolder", "GET rootfolder"])
	}

	@Test func acceptedRemovalBlocksStaleChoiceUntilAbsent() async throws {
		let spy = FolderSpy([(200, list), (204, ""), (200, list), (200, list), (200, "[]")])
		let session = try await configured(spy)
		defer { withExtendedLifetime(session) {} }
		let roots = session.rootFolders
		await roots.refresh()
		let root = try #require(roots.items?.first)
		let choice = try #require(roots.choice(for: root))
		await roots.remove(root)
		#expect(roots.problem == .uncertain)
		#expect(roots.stale)
		roots.acknowledge()
		#expect(roots.resolve(choice) == nil)
		#expect(roots.choice(for: root) == nil)
		await roots.remove(root)
		#expect(await roots.validate(choice) == nil)
		#expect(roots.unresolved)
		await roots.refresh()
		#expect(roots.ready)
		#expect(roots.resolve(choice) == nil)
		#expect(await spy.calls == ["GET rootfolder", "DELETE 7", "GET rootfolder", "GET rootfolder", "GET rootfolder"])
	}

	@Test func acceptedRemovalInvalidatesChoiceEvenIfRefreshFails() async throws {
		let spy = FolderSpy([(200, list), (200, ""), (503, ""), (200, "[]")])
		let session = try await configured(spy)
		defer { withExtendedLifetime(session) {} }
		let roots = session.rootFolders
		await roots.refresh()
		let root = try #require(roots.items?.first)
		let choice = try #require(roots.choice(for: root))
		await roots.remove(root)
		#expect(roots.stale)
		#expect(roots.resolve(choice) == nil)
		await roots.refresh()
		#expect(roots.items?.isEmpty == true)
		#expect(await spy.calls == ["GET rootfolder", "DELETE 7", "GET rootfolder", "GET rootfolder"])
	}

	@Test func uncertainRemovalBlocksReplayThroughFailedRead() async throws {
		let spy = FolderSpy([(200, list), (0, ""), (503, ""), (200, "[]")])
		let session = try await configured(spy)
		let roots = session.rootFolders
		await roots.refresh()
		let root = try #require(roots.items?.first)
		let choice = try #require(roots.choice(for: root))
		await roots.remove(root)
		#expect(roots.problem == .uncertain)
		#expect(roots.resolve(choice) == nil)
		await roots.remove(root)
		await roots.refresh()
		#expect(roots.items?.isEmpty == true)
		#expect(roots.problem == nil)
		#expect(await spy.calls == ["GET rootfolder", "DELETE 7", "GET rootfolder", "GET rootfolder"])
	}

	@Test func fileAndInUseRejectionsDoNotLeakDetails() async throws {
		let spy = FolderSpy([(200, list), (200, #"{"type":"file"}"#), (409, "private"), (200, list)])
		let session = try await configured(spy)
		let roots = session.rootFolders
		await roots.refresh()
		await roots.add("/file")
		#expect(roots.problem == .invalid)
		let root = try #require(roots.items?.first)
		await roots.remove(root)
		#expect(roots.problem == .inUse)
		#expect(roots.problem?.subtitle.contains("private") == false)
		#expect(await spy.calls == ["GET rootfolder", "GET type", "DELETE 7", "GET rootfolder"])
	}
}
