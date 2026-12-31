#if DEBUG
	import Common
	import RadarrAPI
	import SwiftUI

	/// Compare saved Connection settings on both revisions, then open Quality Sizes on head.
	struct QualitySizesCapture: View {
		@State private var session = RadarrSession(
			installationID: UUID(), store: InMemoryKeychain(), transport: SizeFixture())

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

	private struct SizeFixture: RadarrTransport {
		let definitions = #"""
			[{"id":7,"title":"HDTV-720p","weight":6,"quality":{"id":4,"name":"HDTV-720p"},
			"minSize":5.25,"preferredSize":25,"maxSize":60},
			{"id":9,"title":"Bluray-1080p","weight":9,"quality":{"id":7,"name":"Bluray-1080p"},
			"minSize":12,"preferredSize":95.5,"maxSize":null}]
			"""#

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			guard let url = request.url, url.host == "capture.invalid", request.httpMethod == "GET",
				let reply = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
			else { throw URLError(.badURL) }
			let body: String
			switch url.path {
			case "/api/v3/system/status": body = #"{"appName":"Radarr","version":"7.1.2.11103"}"#
			case "/api/v3/qualitydefinition": body = definitions
			case "/api/v3/qualitydefinition/limits": body = #"{"min":0,"max":2000}"#
			default: throw URLError(.unsupportedURL)
			}
			return (Data(body.utf8), reply)
		}
	}
#endif
