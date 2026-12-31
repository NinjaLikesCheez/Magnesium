#if DEBUG
	import Common
	import RadarrAPI
	import SwiftUI

	/// Copy this file alone to the base for a matched Queue → Solar Orchard → Import Preview comparison.
	/// On head, select Solar, choose Night Ferry and check matches to show replacement review.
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

	struct ImportCaptureTransport: RadarrTransport {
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
				let download = url.query?.contains("downloadId=one") == true ? #""downloadId":"one","# : ""
				body = #"""
				[{\#(download)"id":1,"path":"/Inbox/Solar.mkv","relativePath":"Solar.mkv","size":560000000,
				"movie":{"id":4,"title":"Solar Orchard","year":2026},"quality":{"quality":{"id":7,"name":"Bluray-1080p"}},
				"languages":[{"id":1,"name":"English"}],"rejections":[]},
				{\#(download)"id":2,"path":"/Inbox/Sample.mkv","relativePath":"Sample.mkv","size":52000,
				"languages":[{"id":2,"name":"French"}],"quality":{"quality":{"id":4,"name":"HDTV-720p"}},
				"rejections":[{"reason":"Sample file"}]}]
				"""#
			case ("GET", "/api/v3/movie"):
				body = #"[{"id":4,"title":"Solar Orchard","year":2026},{"id":5,"title":"Night Ferry","year":2025}]"#
			case ("GET", "/api/v3/language"):
				body = #"[{"id":1,"name":"English"},{"id":2,"name":"French"}]"#
			case ("GET", "/api/v3/qualitydefinition"):
				body = #"[{"quality":{"id":4,"name":"HDTV-720p"}},{"quality":{"id":7,"name":"Bluray-1080p"}}]"#
			case ("GET", "/api/v3/moviefile"):
				body = url.query == "movieId=5"
					? #"[{"movieId":5,"id":51,"size":420000000,"path":"/Library/Night Ferry.mkv"}]"# : "[]"
			case ("POST", "/api/v3/manualimport"):
				guard let data = request.httpBody, var rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
				else { throw URLError(.badServerResponse) }
				for index in rows.indices {
					let night = rows[index]["movieId"] as? Int == 5
					rows[index]["movie"] = night ? ["id": 5, "title": "Night Ferry"] : ["id": 4, "title": "Solar Orchard"]
					let sample = rows[index]["path"] as? String == "/Inbox/Sample.mkv"
					rows[index]["rejections"] = sample ? [["reason": "Sample file"]] : []
				}
				return (try JSONSerialization.data(withJSONObject: rows), response)
			case ("POST", "/api/v3/command"): throw URLError(.timedOut)
			default: throw URLError(.unsupportedURL)
			}
			return (Data(body.utf8), response)
		}
	}
#endif
