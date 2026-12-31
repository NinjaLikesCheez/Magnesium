#if DEBUG
	import Common
	import RadarrAPI
	import SwiftUI

	// Compare the Movies menu on both revisions. Head: Provider Tests → Indexers → Skyline.
	struct ProviderCapture: View {
		@State private var session = RadarrSession(
			installationID: UUID(), store: InMemoryKeychain(), transport: ProviderFixture())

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

	private struct ProviderFixture: RadarrTransport {
		let providers = #"""
			[{"id":1,"name":"Skyline","implementation":"Newznab","configContract":"NewznabSettings","fields":[
			{"name":"apiKey","label":"API Key","type":"textbox","privacy":"apiKey","value":"********"},
			{"name":"categories","label":"Categories","type":"select","value":[2000],
			"selectOptionsProviderAction":"newznabCategories"},
			{"name":"removeYear","label":"Remove Year","type":"checkbox","advanced":true,"value":false}]}]
			"""#

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			guard let url = request.url, url.host == "capture.invalid" else { throw URLError(.badURL) }
			let body: String
			var status = 200
			switch (request.httpMethod, url.path) {
			case ("GET", "/api/v3/system/status"): body = #"{"appName":"Radarr","version":"7.1.2.11103"}"#
			case ("GET", "/api/v3/movie"): body = #"[{"id":1,"title":"Harbor Lights","year":2025}]"#
			case ("GET", "/api/v3/indexer"): body = providers
			case ("GET", "/api/v3/notification"), ("GET", "/api/v3/downloadclient"): body = "[]"
			case ("POST", "/api/v3/indexer/test"): body = ""; status = 204
			case ("POST", "/api/v3/indexer/testall"): body = #"[{"id":1,"isValid":true}]"#
			case ("POST", "/api/v3/indexer/action/newznabCategories"):
				body = #"{"options":[{"value":2000,"name":"Movies"},{"value":2040,"name":"HD"}]}"#
			default: throw URLError(.unsupportedURL)
			}
			guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
			else { throw URLError(.badServerResponse) }
			return (Data(body.utf8), response)
		}
	}
#endif
