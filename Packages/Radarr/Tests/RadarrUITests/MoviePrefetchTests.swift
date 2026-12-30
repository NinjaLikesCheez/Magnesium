import Foundation
import RadarrAPI
import Testing

@testable import RadarrUI

@MainActor private final class PrefetchTransport: RadarrTransport {
	var host = "\(UUID().uuidString.lowercased()).invalid"
	var secret = UUID().uuidString
	let started = AsyncStream<Void>.makeStream()
	let stopped = AsyncStream<Bool>.makeStream()
	var holdFirst = false
	let revision = "0123456789abcdef0123"
	private(set) var paths: [String] = []

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		guard let url = request.url, url.host == host, url.query == nil, request.httpMethod == "GET",
			request.value(forHTTPHeaderField: "X-Api-Key") == secret
		else {
			Issue.record("Unexpected endpoint, method or installation credential")
			throw URLError(.badURL)
		}
		if url.lastPathComponent == "status" { return try await Probe().send(request) }
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		if url.path == "/movies/api/v3/movie" {
			let rows = (1...20).reversed().map { id in
				"""
				{"id":\(id),"title":"\(id == 2 ? "Other" : "Remake")","monitored":\(id.isMultiple(of: 2)),
				"images":[{"coverType":"poster","url":"https://public.invalid/poster.jpg?h=\(revision)"}]}
				"""
			}
			return (Data("[\(rows.joined(separator: ","))]".utf8), response)
		}
		paths.append(url.path)
		if holdFirst && paths.count == 1 {
			let gate = AsyncStream<Void>.makeStream()
			started.continuation.yield(())
			var iterator = gate.stream.makeAsyncIterator()
			_ = await iterator.next()
			stopped.continuation.yield(Task.isCancelled)
			gate.continuation.finish()
		}
		return (try CoverTransport().bytes, response)
	}

	func library(defaults: UserDefaults) async throws -> Movies.Model {
		let session = RadarrSession(installationID: UUID(), store: VaultDouble(), transport: self)
		let editor = ConnectionForm.Model(session: session)
		editor.address = "https://\(host)/movies"
		editor.secret = secret
		await editor.test()
		try #require(editor.save())
		let model = Movies.Model(session: session, defaults: defaults)
		await model.refresh()
		model.search = "remake"
		model.choices.filter = .monitored
		return model
	}
}

@Suite @MainActor struct MoviePrefetchTests {
	enum Change: CaseIterable, Sendable { case filter, edit, disappear }

	@Test(arguments: Change.allCases)
	func cancelsPendingPosterAndRemainingWindow(_ change: Change) async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let transport = PrefetchTransport()
		let model = try await transport.library(defaults: defaults)
		let covers = try #require(model.covers)
		let query = Movies.Query(model, active: true)
		transport.holdFirst = true
		var displayed: [Int] = []
		let task = Task {
			await query.run(model) { displayed = $0.map(\.id) }
			transport.started.continuation.finish()
		}
		defer { task.cancel() }
		var started = transport.started.stream.makeAsyncIterator()
		try #require(await started.next() != nil)
		#expect(displayed.first == 4)
		switch change {
		case .filter:
			model.choices.filter = .unmonitored
			#expect(query != Movies.Query(model, active: true))
			task.cancel()  // SwiftUI replaces the .task(id:) when its query changes.
		case .edit:
			let editor = ConnectionForm.Model(session: model.session)
			transport.host = "edited.invalid"
			transport.secret = UUID().uuidString
			editor.address = "https://\(transport.host)/movies"
			editor.secret = transport.secret
			await editor.test()
			try #require(editor.save())
			#expect(query != Movies.Query(model, active: true))
			#expect(model.covers == nil)
		case .disappear:
			task.cancel()  // SwiftUI cancels the view task on disappearance.
		}
		await task.value
		var stopped = transport.stopped.stream.makeAsyncIterator()
		#expect(await stopped.next() == true)
		#expect(transport.paths == ["/movies/api/v3/mediacover/4/poster.jpg"])
		#expect(covers.cached(MovieCover(movieID: 4, revision: transport.revision)) == nil)
	}

	@Test func warmsOnlyFirstSixFilteredPostersInDisplayOrderPerInstallation() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let first = PrefetchTransport(), second = PrefetchTransport()
		let models = [try await first.library(defaults: defaults), try await second.library(defaults: defaults)]
		for (transport, model) in zip([first, second], models) {
			let inactive = Movies.Query(model, active: false)
			#expect(inactive != Movies.Query(model, active: true))
			await inactive.run(model) { _ in }
			#expect(transport.paths.isEmpty)
			var displayed: [Int] = []
			await Movies.Query(model, active: true).run(model) { displayed = $0.map(\.id) }
			#expect(displayed == [4, 6, 8, 10, 12, 14, 16, 18, 20])
			#expect(transport.paths == displayed.prefix(6).map { "/movies/api/v3/mediacover/\($0)/poster.jpg" })
			let poster = MovieCover(movieID: 4, revision: transport.revision)
			#expect(model.covers?.cached(poster) != nil)
		}
	}
}
