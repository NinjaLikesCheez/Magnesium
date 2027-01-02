import Common
import Foundation
import RadarrAPI
import SwiftUI
import Testing
import UIKit

@testable import RadarrUI

/// Isolated calendar destination, fixed local clock, synthetic installation. No file picker or network access.
@Suite(.tags(.radarrCalendar)) @MainActor struct RadarrCalendarJourneyTests {
	@Test func releaseCalendar() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		defer {
			window.isHidden = true
			window.rootViewController = nil
		}
		let transport = CalendarFixture()
		let session = RadarrSession(installationID: UUID(), store: InMemoryKeychain(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = transport.base.fixture.address
		editor.secret = transport.base.secret
		editor.beginTest()
		let attempt = try #require(editor.attempt)
		await editor.test(attempt)
		try #require(editor.save())
		var calendar = Calendar(identifier: .gregorian)
		calendar.firstWeekday = 1
		calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
		let now = try Date("2026-03-08T12:00:00Z", strategy: .iso8601)
		let model = ReleaseCalendar.Model(session: session, now: now)
		let view = NavigationStack { ReleaseCalendar(model: model, now: { now }) }
			.environment(\.calendar, calendar).environment(\.timeZone, calendar.timeZone)
			.environment(\.scenePhase, .active)
		window.rootViewController = UIHostingController(rootView: view)
		window.isHidden = false
		try await capture("01-up-next", window: window) {
			model.visible(model.query(calendar))?.count == 4 && model.tags.count == 2
		}
		model.mode = .month
		try await capture("02-month", window: window) { model.visible(model.query(calendar))?.count == 4 }
		model.mode = .week
		model.filter.tags = [5]
		model.filter.kinds = [.digital]
		try await capture("03-filtered-week", window: window) { model.visible(model.query(calendar))?.count == 1 }
		let selected = try #require(model.visible(model.query(calendar))?.first)
		model.open(selected)
		#expect(model.selectedMovie == 7)
		try await capture("04-detail", window: window) {
			transport.base.audit.contains("GET /api/v3/movie/7")
		}
	}

	private func capture(_ name: String, window: UIWindow, ready: () -> Bool) async throws {
		let deadline = ContinuousClock.now + .seconds(8)
		while !ready() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
		try #require(ready())
		try await Task.sleep(for: .milliseconds(500))
		window.layoutIfNeeded()
		let png = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in
			#expect(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
		}
		Attachment.record(png, named: "\(name).png")
	}
}

@MainActor private final class CalendarFixture: RadarrTransport {
	let base = JourneyTransport(.blue)

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		guard ["/api/v3/calendar", "/api/v3/tag"].contains(url.path) else { return try await base.send(request) }
		guard request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil,
			request.value(forHTTPHeaderField: "X-Api-Key") == base.secret,
			url.absoluteString.hasPrefix(base.fixture.address + "/api/v3/")
		else { throw URLError(.badURL) }
		let json: String
		if url.lastPathComponent == "tag" {
			try #require(url.query == nil)
			json = #"[{"id":5,"label":"Festival"},{"id":6,"label":"Family"}]"#
		} else {
			let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
			try #require(items?.map(\.name) == ["start", "end", "unmonitored"])
			json = #"""
				[{"id":7,"title":"Lunar Harbour","monitored":true,"tags":[5],
				"inCinemas":"2026-03-08T00:00:00Z","digitalRelease":"2026-03-08","physicalRelease":"2026-03-13"},
				{"id":11,"title":"Paper Moons","monitored":false,"tags":[6],"digitalRelease":"2026-03-10"}]
				"""#
		}
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(json.utf8), response)
	}
}
