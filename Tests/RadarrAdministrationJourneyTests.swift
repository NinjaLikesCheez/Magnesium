import Common
import Foundation
import RadarrAPI
import SwiftUI
import Testing
import UIKit

@testable import RadarrUI

/// Component captures, not tap automation. The fixture rejects every mutation.
@Suite @MainActor struct RadarrAdministrationJourneyTests {
	@Test func readOnlyAdministration() async throws {
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		defer {
			window.isHidden = true
			window.rootViewController = nil
		}
		let transport = AdministrationFixture()
		let session = RadarrSession(installationID: UUID(), store: InMemoryKeychain(), transport: transport)
		let editor = ConnectionForm.Model(session: session)
		editor.address = transport.base.fixture.address
		editor.secret = transport.base.secret
		editor.beginTest()
		let attempt = try #require(editor.attempt)
		await editor.test(attempt)
		try #require(editor.save())
		let name = "Blue Cinema"
		try await capture("01-connection", window, ConnectionForm(session: session, name: name))
		try await capture("02-administration", window, RadarrAdministration(session: session, name: name))
		try await capture("03-mappings", window, RemoteMappings(session: session, name: name)) {
			session.mappings.ready && session.mappings.rows?.count == 1
		}
		#expect(transport.base.audit == ["GET /api/v3/system/status"])
		#expect(transport.reads == ["remotepathmapping", "downloadclient"])
		// Compare an unknown reply (original controls) with a confirmed partial reply.
		for omitted in [false, true] {
			let item = session.exclusions.reserve(42)
			session.exclusions.markUncertain(42, attempt: item, omitted: omitted)
			let frame = omitted ? "05-omission" : "04-unknown"
			let count = transport.reads.count
			try await capture(frame, window, ListExclusionEditor(session: session)) { transport.reads.count > count }
		}
		#expect(transport.reads.suffix(2) == ["paged", "paged"])
	}

	private func capture<Content: View>(
		_ name: String, _ window: UIWindow, _ content: Content, ready: () -> Bool = { true }
	) async throws {
		let view = NavigationStack { content }
			.environment(\.dynamicTypeSize, .large).environment(\.locale, Locale(identifier: "en_US"))
		window.overrideUserInterfaceStyle = .light
		window.isHidden = true
		window.rootViewController = nil
		window.rootViewController = UIHostingController(rootView: view)
		window.isHidden = false
		let deadline = ContinuousClock.now + .seconds(8)
		while !ready() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
		try #require(ready())
		try await Task.sleep(for: .milliseconds(400))
		window.layoutIfNeeded()
		let png = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in
			#expect(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
		}
		Attachment.record(png, named: "\(name).png")
	}
}

@MainActor private final class AdministrationFixture: RadarrTransport {
	let base = JourneyTransport(.blue)
	var reads: [String] = []

	func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
		let url = try #require(request.url)
		if url.path == "/api/v3/system/status" { return try await base.send(request) }
		guard request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil,
			request.value(forHTTPHeaderField: "X-Api-Key") == base.secret,
			url.absoluteString == base.fixture.address + "/api/v3/" + url.lastPathComponent
				|| url.absoluteString.hasPrefix(base.fixture.address + "/api/v3/exclusions/paged?")
		else { throw URLError(.badURL) }
		let json: String
		switch url.lastPathComponent {
		case "paged":
			json = #"{"page":1,"pageSize":50,"totalRecords":0,"records":[]}"#
		case "remotepathmapping":
			json = #"[{"id":7,"host":"box.invalid","remotePath":"D:\\Films\\","localPath":"/incoming/movies/"}]"#
		case "downloadclient":
			json = #"""
				[{"id":3,"configContract":"ClientSettings","implementation":"Client",
				"fields":[{"name":"host","type":"textbox","value":"box.invalid"}]}]
				"""#
		default: throw URLError(.badURL)
		}
		reads.append(url.lastPathComponent)
		let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
		return (Data(json.utf8), response)
	}
}
