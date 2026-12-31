import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

@Suite @MainActor struct DiagnosticsTests {
	private func configured(_ server: DiagnosticServer) async throws -> RadarrSession {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: server)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://example.invalid/movies"
		editor.secret = server.key
		await editor.test()
		try #require(editor.save())
		return session
	}

	@Test func scopedAndRedacted() async throws {
		let first = try await configured(DiagnosticServer(version: "6.0.4.10291"))
		let second = try await configured(DiagnosticServer(version: "7.1.2.11103"))
		let model = Diagnostics.Model(session: first)
		let other = Diagnostics.Model(session: second)
		await model.refresh()
		await other.refresh()
		#expect(model.status.value?.version == "6.0.4.10291")
		#expect(other.status.value?.version == "7.1.2.11103")
		#expect(model.health.value?.map(\.severity) == [.warning, .unknown])
		#expect(model.health.value?.first?.linksToFolders == true)
		#expect(model.storage.value?.map(\.hasCapacity) == [false, false, false, true])
		#expect(model.summary == "Radarr 6 · Linux\nHealth: 1 warning, 1 unknown\nStorage: 4 volumes, 3 unknown")
		first.invalidateForRemoval(removed: true)
		#expect(model.summary == nil)
		#expect(other.summary?.hasPrefix("Radarr 7") == true)
	}

	@Test func duplicateLabelsShowMountsOnlyLocally() async throws {
		let session = try await configured(DiagnosticServer(version: "7.1.2.11103"))
		let model = Diagnostics.Model(session: session)
		await model.refresh()
		let disks = try #require(model.storage.value)
		#expect(Diagnostics.volumeTitles(disks) == ["Media\n/hidden", "Media\n/other", "/archive", "Volume 4"])
		#expect(model.summary == "Radarr 7 · Linux\nHealth: 1 warning, 1 unknown\nStorage: 4 volumes, 3 unknown")
	}

	@Test(arguments: [false, true])
	func overlappingRefreshIgnoresLateStorage(fails: Bool) async throws {
		let server = DiagnosticServer(version: "7.1.2.11103")
		let session = try await configured(server)
		let model = Diagnostics.Model(session: session)
		await server.pauseNextDisk()
		let older = Task { await model.refresh() }
		let reply = try await server.pendingDisk()
		#expect(model.storage.loading)
		await model.storage.refresh()
		#expect(model.storage.value?.count == 4)
		#expect(!model.storage.loading)
		reply.resume(returning: fails)
		await older.value
		#expect(model.storage.value?.count == 4)
		#expect(model.storage.problem == nil)
		#expect(!model.storage.loading)
		#expect(model.summary?.hasSuffix("Storage: 4 volumes, 3 unknown") == true)
	}

	@Test(arguments: [false, true])
	func replacementIgnoresLateStorage(fails: Bool) async throws {
		let server = DiagnosticServer(version: "7.1.2.11103")
		let session = try await configured(server)
		let old = Diagnostics.Model(session: session)
		await old.status.refresh()
		#expect(old.summary != nil)
		await server.pauseNextDisk()
		let pending = Task { await old.storage.refresh() }
		let reply = try await server.pendingDisk()
		await server.replaceHost()
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://replacement.invalid/movies"
		editor.secret = server.key
		await editor.test()
		#expect(editor.save())
		#expect(session.generation != old.generation)
		#expect(old.summary == nil)
		let current = Diagnostics.Model(session: session)
		await current.refresh()
		let summary = current.summary
		#expect(summary?.hasSuffix("Storage: 4 volumes, 3 unknown") == true)
		reply.resume(returning: fails)
		await pending.value
		#expect(!old.storage.loading)
		#expect(old.storage.value == nil)
		#expect(old.storage.problem == nil)
		#expect(old.summary == nil)
		#expect(current.summary == summary)
		#expect(current.storage.problem == nil)
	}

	@Test func partialFailureAndIsolatedRetry() async throws {
		let server = DiagnosticServer(version: "7.1.2.11103")
		let session = try await configured(server)
		let model = Diagnostics.Model(session: session)
		await model.refresh()
		await server.failOnce()
		await model.refresh()
		#expect(model.storage.problem != nil)
		#expect(model.storage.value?.count == 4)
		#expect(model.health.problem == nil)
		#expect(model.summary?.contains("Storage: stale") == true)
		let start = await server.routes.count
		await model.storage.refresh()
		let routes = await server.routes
		#expect(Array(routes.dropFirst(start)) == ["diskspace"])
		#expect(model.storage.problem == nil)
		#expect(model.storage.value?.isEmpty == true)
	}
}

private actor DiagnosticServer: RadarrTransport {
	let key = UUID().uuidString
	let version: String
	private(set) var routes: [String] = []
	private var fail = false
	private var empty = false
	private var pauseDisk = false
	private var host = "example.invalid"
	private var pending: CheckedContinuation<Bool, Never>?

	init(version: String) { self.version = version }
	func failOnce() { fail = true }
	func pauseNextDisk() { pauseDisk = true }
	func replaceHost() { host = "replacement.invalid" }

	func pendingDisk() async throws -> CheckedContinuation<Bool, Never> {
		let deadline = ContinuousClock.now + .seconds(3)
		while pending == nil && ContinuousClock.now < deadline { await Task.yield() }
		defer {
			pauseDisk = false
			pending = nil
		}
		return try #require(pending)
	}

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		guard request.httpMethod == "GET", request.httpBody == nil, url.query == nil,
			url.host == host, url.path.hasPrefix("/movies/api/v3/"),
			request.value(forHTTPHeaderField: "X-Api-Key") == key
		else { throw RadarrError.validation }
		routes.append(url.lastPathComponent)
		let body: String
		switch url.path {
		case "/movies/api/v3/system/status":
			body = #"{"appName":"Radarr","version":"\#(version)","isLinux":true,"instanceName":"hidden.invalid"}"#
		case "/movies/api/v3/health":
			body = #"""
			[{"id":0,"source":"RootFolderCheck","type":"warning","message":"Missing /hidden"},
			{"id":0,"type":"future","message":"hidden.invalid","wikiUrl":"https://hidden.invalid"}]
			"""#
		case "/movies/api/v3/diskspace":
			if pauseDisk {
				pauseDisk = false
				// Deliberately ignore cancellation until the test releases the obsolete request.
				let fails = await withCheckedContinuation { pending = $0 }
				if fails { throw RadarrError.validation }
				body = "[]"
				break
			}
			if fail {
				fail = false
				empty = true
				throw CancellationError()
			}
			body = empty ? "[]" : #"""
			[{"path":"/hidden","label":"Media","freeSpace":null},
			{"path":"/other","label":"Media","totalSpace":0,"freeSpace":0},
			{"path":"/archive","totalSpace":3,"freeSpace":4},{"totalSpace":5000000000,"freeSpace":0}]
			"""#
		default: throw RadarrError.validation
		}
		let reply = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(body.utf8), reply)
	}
}
