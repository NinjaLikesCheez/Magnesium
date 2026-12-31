#if DEBUG
	import Common
	import RadarrAPI
	import SwiftUI

	/// Copy this file alone to the base for a matched Queue / Download comparison.
	struct ImportCapture: View {
		@State private var session = RadarrSession(
			installationID: UUID(), store: InMemoryKeychain(), transport: ImportCaptureTransport())

		var body: some View {
			if session.isConfigured {
				NavigationStack {
					MovieQueue(session: session, name: "Blue Cinema")
				}
				.environment(\.radarrName, "Blue Cinema")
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

	// Open Solar Orchard or inspect /Inbox, then tap Scan and Import… and stop at the warning.
	#Preview("Import · scan confirmation") { ImportCapture() }

	private struct ImportCaptureTransport: RadarrTransport {
		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			guard let url = request.url, url.host == "capture.invalid",
				let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
			else { throw URLError(.badURL) }
			let body: String
			switch (request.httpMethod, url.path) {
			case ("GET", "/api/v3/system/status"): body = #"{"appName":"Radarr","version":"7.1.2.11103"}"#
			case ("GET", "/api/v3/queue"):
				body = #"""
				{"page":1,"pageSize":50,"totalRecords":2,"records":[
				{"id":8,"title":"Solar Orchard","status":"completed","downloadId":"one","outputPath":"/Inbox",
				"trackedDownloadState":"importBlocked","statusMessages":[{"messages":["Review movie match"]}]},
				{"id":9,"title":"Night Ferry","status":"downloading","downloadId":"two","size":1000,"sizeleft":250}]}
				"""#
			case ("GET", "/api/v3/filesystem"):
				body = url.query?.contains("path=/Inbox") == true
					? #"{"parent":"/","directories":[]}"#
					: #"{"directories":[{"type":"folder","name":"Inbox","path":"/Inbox"}]}"#
			case ("GET", "/api/v3/manualimport") where url.query?.contains("downloadId=two") == true:
				body = "[]"
			case ("GET", "/api/v3/manualimport"):
				body = #"""
				[{"id":1,"path":"/Inbox/Solar.mkv","relativePath":"Solar.mkv",
				"movie":{"id":4,"title":"Solar Orchard","year":2026},"quality":{"quality":{"name":"Bluray-1080p"}},
				"languages":[{"name":"English"}],"rejections":[]},
				{"id":2,"path":"/Inbox/Sample.mkv","relativePath":"Sample.mkv","languages":[{"name":"French"}],
				"quality":{"quality":{"name":"HDTV-720p"}},"rejections":[{"reason":"Sample file"}]}]
				"""#
			case ("POST", "/api/v3/command"): throw URLError(.timedOut)
			default: throw URLError(.unsupportedURL)
			}
			return (Data(body.utf8), response)
		}
	}
#endif
