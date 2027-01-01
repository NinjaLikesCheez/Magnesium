import Common
import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

private actor MappingSpy: RadarrTransport {
	private var lists: [[RemoteMapping]]
	private(set) var writes = 0

	init(_ lists: [[RemoteMapping]]) { self.lists = lists }

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		if request.httpMethod != "GET" {
			writes += 1
			throw URLError(.timedOut)
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		if url.lastPathComponent == "downloadclient" { return (Data("[]".utf8), response) }
		try #require(url.lastPathComponent == "remotepathmapping" && !lists.isEmpty)
		return (try JSONEncoder().encode(lists.removeFirst()), response)
	}
}

@Suite @MainActor struct MappingTests {
	private func configured(_ spy: MappingSpy) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: InMemoryKeychain(), transport: spy)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://server.invalid/movies"
		editor.secret = UUID().uuidString
		await editor.test()
		try #require(editor.save())
		return session
	}

	@Test func existingRootBlocksDescendantWithoutWrite() async throws {
		let root = RemoteMapping(id: 1, host: "nas", remotePath: "/", localPath: "/library")
		let spy = MappingSpy([[root]])
		let session = try await configured(spy)
		await session.mappings.refresh()
		let child = RemoteMapping(host: "NAS", remotePath: "/downloads", localPath: "/incoming")
		#expect(child.conflicts(with: [root]))
		#expect(await session.mappings.change(child, original: nil, removing: false) == false)
		#expect(await spy.writes == 0)
	}

	@Test(arguments: [("/", "/downloads"), (#"C:\"#, "c:/downloads"), ("//nas/share", #"\\NAS\share\downloads"#)])
	func proposedRootBlocksExistingDescendant(root: String, child: String) async throws {
		let existing = RemoteMapping(id: 1, host: "nas", remotePath: child, localPath: "/library")
		let spy = MappingSpy([[existing]])
		let session = try await configured(spy)
		await session.mappings.refresh()
		let draft = RemoteMapping(host: "NAS", remotePath: root, localPath: "/incoming")
		try #require(draft.valid && draft.conflicts(with: [existing]))
		#expect(await session.mappings.change(draft, original: nil, removing: false) == false)
		#expect(await spy.writes == 0)
	}

	@Test func staleDeleteCannotUseReassignedID() async throws {
		let old = RemoteMapping(id: 5, host: "nas", remotePath: "/queue", localPath: "/caf\u{e9}")
		var next = old
		next.localPath = "/cafe\u{301}"
		let spy = MappingSpy([[old], [next]])
		let session = try await configured(spy)
		await session.mappings.refresh()
		#expect(await session.mappings.change(old, original: old, removing: true) == false)
		#expect(session.mappings.stale)
		#expect(await spy.writes == 0)
	}

	@Test(arguments: [true, false]) func lostReplyRequiresUniqueReadback(persisted: Bool) async throws {
		let draft = RemoteMapping(host: "nas", remotePath: "/queue", localPath: "/incoming")
		var created = draft
		created.id = 7
		let spy = MappingSpy([[], [], persisted ? [created] : []])
		let session = try await configured(spy)
		await session.mappings.refresh()
		#expect(await session.mappings.change(draft, original: nil, removing: false) == persisted)
		#expect(session.mappings.unresolved == !persisted)
		#expect(await session.mappings.change(draft, original: nil, removing: false) == false)
		#expect(await spy.writes == 1)
	}
}
