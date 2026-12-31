#if DEBUG
	import Common
	import RadarrAPI
	import SwiftUI

	/// Compare Connection settings on both revisions, then open Custom Formats on head.
	struct CustomFormatsCapture: View {
		@State private var session = RadarrSession(
			installationID: UUID(), store: InMemoryKeychain(), transport: FormatFixture())

		var body: some View {
			NavigationStack {
				if session.isConfigured {
					ConnectionForm(session: session, name: "Blue Cinema")
				} else {
					ProgressView().task {
						let editor = ConnectionForm.Model(session: session)
						editor.address = "https://capture.invalid"
						editor.secret = UUID().uuidString
						editor.beginTest()
						if let attempt = editor.attempt { await editor.test(attempt) }
						_ = editor.save()
					}
				}
			}
		}
	}

	private struct FormatFixture: RadarrTransport {
		let formats = #"""
			[{"id":1,"name":"Extended Edition","includeCustomFormatWhenRenaming":true,
			"specifications":[{"name":"Extended","implementation":"ReleaseTitleSpecification","negate":false,
			"required":true,"fields":[{"name":"value","type":"textbox","value":"extended"}]}]},
			{"id":2,"name":"Cinema Audio","includeCustomFormatWhenRenaming":false,
			"specifications":[{"name":"Surround","implementation":"ReleaseTitleSpecification","negate":false,
			"required":false,"fields":[{"name":"value","type":"textbox","value":"surround"}]}]}]
			"""#

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			guard let url = request.url, url.host == "capture.invalid", request.httpMethod == "GET",
				let reply = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
			else { throw URLError(.badURL) }
			let body: String
			switch url.path {
			case "/api/v3/system/status": body = #"{"appName":"Radarr","version":"7.1.2.11103"}"#
			case "/api/v3/customformat": body = formats
			case "/api/v3/customformat/schema":
				body = #"""
					[{"implementation":"ReleaseTitleSpecification","implementationName":"Release Title",
					"fields":[{"name":"value","label":"Expression","type":"textbox","value":""}]}]
					"""#
			case "/api/v3/qualityprofile":
				body = #"""
					[{"id":9,"name":"Theater","minFormatScore":0,"cutoffFormatScore":80,"minUpgradeFormatScore":1,
					"formatItems":[{"format":1,"score":80},{"format":2,"score":0}]}]
					"""#
			default: throw URLError(.unsupportedURL)
			}
			return (Data(body.utf8), reply)
		}
	}
#endif
