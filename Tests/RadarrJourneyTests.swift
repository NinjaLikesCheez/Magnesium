import Combine
import Common
import Foundation
import MagnesiumModule
import RadarrAPI
import SwiftUI
import Testing
import UIKit

@testable import Magnesium
@testable import RadarrUI
@testable import SonarrUI

@Suite @MainActor struct RadarrJourneyTests {
	@Test(.tags(.integrationRename)) func readOnlyJourney() async throws {
		let suite = UUID().uuidString
		let defaults = try #require(UserDefaults(suiteName: suite))
		defer { defaults.removePersistentDomain(forName: suite) }
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let journey = Journey(window: window, defaults: defaults)
		defer { journey.finish() }

		let first = try journey.install(.amber)
		let second = try journey.install(.blue)
		journey.launch()
		let amber = try await journey.configure(first, library: .amber)
		try await journey.recoverOffline(amber)
		let detail = try await journey.open(amber, library: .amber)
		try await journey.retryExtras(detail)

		// Hold a second read across a real AppView identity change. The transport ignores cancellation.
		let oldRevision = detail.movie.revision
		let server = try #require(journey.servers[.amber])
		server.holdNextMovie = true
		let retry = UUID()
		detail.movie.retry = retry
		try await journey.wait { server.waiting }
		let blue = try await journey.configure(second, library: .blue)
		let current = try await journey.open(blue, library: .blue)
		try await journey.wait { server.cancelled }
		try #require(detail.movie.retry == retry)
		server.release()
		// Part.load clears its retry in defer, after accepting or rejecting the response.
		try await journey.wait { detail.movie.retry == nil }
		#expect(detail.movie.revision == oldRevision)
		#expect(current.movie.value?.summary.title == LibraryFixture.blue.title)
		#expect(journey.store.selected?.id == second)
		try await journey.capture("blue-after-late-response")

		let television = try #require(journey.store.add("sonarr"))
		try await journey.wait { journey.vault.sonarrRead == television.id.uuidString }
		try await journey.capture("sonarr-setup")
		journey.store.select(first)
		let returned = try await journey.library(.amber, id: first)
		#expect(returned.session === amber.session)
		journey.store.select(second)
		_ = try await journey.library(.blue, id: second)

		journey.launch()
		try #require(journey.store.selected?.id == second)
		let restored = try await journey.library(.blue, id: second)
		#expect(restored.session !== blue.session)
		_ = try await journey.open(restored, library: .blue)
		journey.store.select(first)
		let other = try await journey.library(.amber, id: first)
		#expect(other.session !== amber.session)
		_ = try await journey.open(other, library: .amber)
		for server in journey.servers.values { server.verify() }
	}

	@Test func auditRejectsWritesAndCrossedCredentialsWithoutRecordingRequestData() throws {
		let server = JourneyTransport(.amber)
		let url = try #require(URL(string: LibraryFixture.amber.address + "/api/v3/movie"))
		var request = URLRequest(url: url)
		request.setValue(server.secret, forHTTPHeaderField: "X-Api-Key")
		request.setValue("application/json", forHTTPHeaderField: "Accept")
		#expect(server.route(request) == .movies)
		for method in ["POST", "PUT", "PATCH", "DELETE", "HEAD"] {
			request.httpMethod = method
			#expect(server.route(request) == nil)
		}
		request.httpMethod = "GET"
		request.url = URL(string: LibraryFixture.blue.address + "/api/v3/movie")
		#expect(server.route(request) == nil)
		request.url = url.appending(queryItems: [URLQueryItem(name: "apikey", value: "unexpected")])
		#expect(server.route(request) == nil)
		request.url = url
		request.setValue("unexpected", forHTTPHeaderField: "X-Api-Key")
		#expect(server.route(request) == nil)
		#expect(server.audit.isEmpty)
	}
}

@MainActor private final class Journey {
	let window: UIWindow
	let defaults: UserDefaults
	let vault = JourneyVault()
	let servers = Dictionary(uniqueKeysWithValues: LibraryFixture.allCases.map { ($0, JourneyTransport($0)) })
	private var installations: [UUID: JourneyTransport] = [:]
	private var form: RadarrUI.ConnectionForm.Model?
	private var movies: Movies.Model?
	private var detail: MovieDetail.Model?
	private var sequence = 0
	private(set) var store: IntegrationStore

	init(window: UIWindow, defaults: UserDefaults) {
		self.window = window
		self.defaults = defaults
		store = IntegrationStore(catalog: [.radarr(defaults: defaults, store: vault)], defaults: defaults)
	}

	func install(_ fixture: LibraryFixture) throws -> UUID {
		let item = try #require(store.add("radarr"))
		let server = try #require(servers[fixture])
		installations[item.id] = server
		store.rename(item.id, to: fixture.rawValue.capitalized)
		return item.id
	}

	func launch() {
		window.rootViewController = nil
		form = nil
		movies = nil
		detail = nil
		let definition = ModuleDefinition.radarr(defaults: defaults, store: vault) { [installations] id, keychain in
			guard let transport = installations[id] else { preconditionFailure("Unregistered test installation") }
			return RadarrSession(installationID: id, store: keychain, transport: transport)
		}
		store = IntegrationStore(catalog: [definition, .sonarr(store: vault)], defaults: defaults)
		let root = AppView().environment(store).environment(\.scenePhase, .active)
			.environment(\.radarrScreen) { [weak self] screen in
				switch screen {
				case .setup(let model): self?.form = model
				case .movies(let model): self?.movies = model
				case .detail(let model): self?.detail = model
				}
			}
		window.rootViewController = UIHostingController(rootView: root)
		window.isHidden = false
	}

	func configure(_ id: UUID, library fixture: LibraryFixture) async throws -> Movies.Model {
		store.select(id)
		try await wait { self.form?.session.installationID == id }
		let editor = try #require(form)
		try #require(!editor.session.isConfigured)
		try await capture("setup-\(fixture.rawValue)")
		let server = try #require(servers[fixture])
		editor.address = fixture.address
		editor.secret = server.secret
		editor.beginTest()
		try await wait { editor.attempt == nil }
		try #require(editor.version == fixture.version)
		try #require(editor.save())
		return try await library(fixture, id: id)
	}

	func library(_ fixture: LibraryFixture, id: UUID) async throws -> Movies.Model {
		let poster = MovieCover(movieID: 7, revision: nil)
		try await wait {
			self.movies?.session.installationID == id && self.movies?.movies?.first?.title == fixture.title
				&& self.movies?.covers?.cached(poster) != nil
		}
		let model = try #require(movies)
		#expect(model.movies?.map(\.id) == [7])
		#expect(model.covers?.installationID == id)
		#expect(model.covers?.cached(poster)?.width == fixture.width)
		try await capture("movies-\(fixture.rawValue)")
		return model
	}

	func open(_ model: Movies.Model, library fixture: LibraryFixture) async throws -> MovieDetail.Model {
		detail = nil
		model.selected = try #require(model.movies?.first?.id)
		let backdrop = MovieCover(movieID: 7, kind: .fanart, revision: nil)
		try await wait {
			self.detail?.movie.value?.summary.title == fixture.title && self.detail?.fileSnapshot.rows?.first?.movieId == 7
				&& self.detail?.credits.value?.first?.personName == fixture.cast && model.covers?.cached(backdrop) != nil
		}
		try await capture("detail-\(fixture.rawValue)")
		return try #require(detail)
	}

	func recoverOffline(_ model: Movies.Model) async throws {
		let server = try #require(servers[.amber])
		server.offline = true
		await model.refresh()
		#expect(model.isStale && model.problem != nil)
		#expect(model.movies?.first?.title == LibraryFixture.amber.title)
		try await capture("offline-amber")
		server.offline = false
		await model.refresh()
		#expect(!model.failed && model.problem == nil)
		#expect(model.movies?.first?.title == LibraryFixture.amber.title)
	}

	func retryExtras(_ model: MovieDetail.Model) async throws {
		try await wait { model.extras.problem != nil }
		let server = try #require(servers[.amber])
		let before = server.audit.count
		let revision = model.movie.revision
		model.extras.retry = UUID()
		try await wait { model.extras.retry == nil && model.extras.value?.first?.movieId == 7 }
		#expect(Array(server.audit.dropFirst(before)) == ["GET " + JourneyTransport.Route.extras.rawValue])
		#expect(model.extras.problem == nil && model.movie.revision == revision)
	}

	func wait(_ ready: () -> Bool, line: Int = #line) async throws {
		let deadline = ContinuousClock.now + .seconds(8)
		while !ready() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
		try #require(ready(), "Journey timed out at line \(line)")
	}

	func capture(_ name: String) async throws {
		// Only for settling the navigation animation; readiness is checked separately above.
		try await Task.sleep(for: .milliseconds(500))
		sequence += 1
		window.layoutIfNeeded()
		let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
		let image = renderer.pngData { _ in
			#expect(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
		}
		Attachment.record(image, named: "\(sequence)-\(name).png")
	}

	func finish() {
		window.isHidden = true
		window.rootViewController = nil
		for server in servers.values {
			server.release()
			Attachment.record(Data(server.audit.joined(separator: "\n").utf8), named: "\(server.fixture.rawValue).txt")
		}
	}
}

private final class JourneyVault: Keychain {
	private let memory = InMemoryKeychain()
	var sonarrRead: String?
	var changePublisher: AnyPublisher<KeychainChange, Never> { memory.changePublisher }

	func data(for query: KeychainQuery) -> Data? {
		if query.service == "Magnesium.Sonarr" { sonarrRead = query.account }
		return memory.data(for: query)
	}

	func set(_ data: Data, for query: KeychainQuery) { memory.set(data, for: query) }
	func removeData(for query: KeychainQuery) { memory.removeData(for: query) }
}
