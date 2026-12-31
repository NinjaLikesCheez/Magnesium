#if DEBUG
	import Common
	import RadarrAPI
	import SwiftUI

	/// Mount on both revisions to compare Connection settings. Refresh Storage once for stale data.
	struct DiagnosticsCapture: View {
		@State private var session = RadarrSession(
			installationID: UUID(), store: InMemoryKeychain(), transport: DiagnosticsFixture())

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

	private actor DiagnosticsFixture: RadarrTransport {
		private var reads = 0

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			guard let url = request.url, url.host == "capture.invalid", request.httpMethod == "GET", url.query == nil,
				let reply = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
			else { throw URLError(.badURL) }
			let body: String
			switch url.path {
			case "/api/v3/system/status":
				body = #"{"appName":"Radarr","version":"7.1.2.11103","isLinux":true,"isDocker":true}"#
			case "/api/v3/health":
				body = #"[{"type":"warning","source":"RootFolderCheck","message":"Archive is unavailable."}]"#
			case "/api/v3/diskspace":
				reads += 1
				if reads == 2 { throw URLError(.timedOut) }
				body = #"[{"label":"Cinema","freeSpace":750000000000,"totalSpace":2000000000000},{"label":"Archive"}]"#
			case "/api/v3/rootfolder": body = "[]"
			default: throw URLError(.unsupportedURL)
			}
			return (Data(body.utf8), reply)
		}
	}

	#Preview("Diagnostics") { DiagnosticsCapture() }
#endif
