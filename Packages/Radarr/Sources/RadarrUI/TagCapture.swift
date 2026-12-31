#if DEBUG
	import Common
	import RadarrAPI
	import SwiftUI

	/// Compare the Movies menu on both revisions; open Tags, then harbor or Evening films on head.
	struct TagCapture: View {
		@State private var session = RadarrSession(
			installationID: UUID(), store: InMemoryKeychain(), transport: TagFixture())

		var body: some View {
			NavigationStack {
				if session.covers != nil, let defaults = UserDefaults(suiteName: session.installationID.uuidString) {
					Movies(session: session, name: "Blue Cinema", defaults: defaults)
				} else {
					ProgressView().task {
						let form = ConnectionForm.Model(session: session)
						form.address = "https://capture.invalid"
						form.secret = UUID().uuidString
						form.beginTest()
						if let attempt = form.attempt { await form.test(attempt) }
						_ = form.save()
					}
				}
			}
		}
	}

	private struct TagFixture: RadarrTransport {
		let details = #"""
			[{"id":7,"label":"harbor","movieIds":[1,2],"indexerIds":[5],"autoTagIds":[3],"notificationIds":[],
			"delayProfileIds":[],"releaseProfileIds":[],"downloadClientIds":[],"importListIds":[]},
			{"id":8,"label":"weekend","movieIds":[],"indexerIds":[],"autoTagIds":[],"notificationIds":[],
			"delayProfileIds":[],"releaseProfileIds":[],"downloadClientIds":[],"importListIds":[]}]
			"""#
		let condition = #"""
			{"implementation":"YearSpecification","implementationName":"Year","name":"Recent","required":true,
			"negate":false,"fields":[{"name":"min","label":"Minimum year","type":"number","value":2020},
			{"name":"max","label":"Maximum year","type":"number","value":2026}]}
			"""#

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			guard let url = request.url, url.host == "capture.invalid", request.httpMethod == "GET",
				let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
			else { throw URLError(.badURL) }
			let body: String
			switch url.path {
			case "/api/v3/system/status": body = #"{"appName":"Radarr","version":"7.1.2.11103"}"#
			case "/api/v3/movie":
				body = #"[{"id":1,"title":"Harbor Lights","year":2025},{"id":2,"title":"High Tide","year":2024}]"#
			case "/api/v3/tag": body = #"[{"id":7,"label":"harbor"},{"id":8,"label":"weekend"}]"#
			case "/api/v3/tag/detail": body = details
			case "/api/v3/autotagging/schema": body = "[\(condition)]"
			case "/api/v3/autotagging":
				body = #"""
					[{"id":3,"name":"Evening films","removeTagsAutomatically":false,"tags":[7],"specifications":[\#(condition)]}]
					"""#
			default: throw URLError(.unsupportedURL)
			}
			return (Data(body.utf8), response)
		}
	}
#endif
