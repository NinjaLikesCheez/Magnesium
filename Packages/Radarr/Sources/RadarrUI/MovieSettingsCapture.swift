#if DEBUG
	import Common
	import RadarrAPI
	import SwiftUI

	/// Copy this file alone to the base for a matched Movie Detail capture.
	struct MovieSettingsCapture: View {
		@State private var session = RadarrSession(
			installationID: UUID(), store: InMemoryKeychain(), transport: SettingsCaptureTransport())

		var body: some View {
			NavigationStack {
				if let covers = session.covers {
					MovieDetail(id: 7, session: session, covers: covers, name: "Blue Cinema")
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

	private actor SettingsCaptureTransport: RadarrTransport {
		private var movie = """
			{"id":7,"title":"Solar Orchard","year":2026,"tmdbId":42,"monitored":true,"hasFile":true,
			"movieFileId":11,"qualityProfileId":1,"minimumAvailability":"released","tags":[3],"path":"/Films/Solar"}
			"""
		private var moveRequested = false
		private let file = #"{"movieId":7,"id":11,"relativePath":"Solar.mkv","size":1500000000,"#
			+ #""path":"/Films/Solar/Solar.mkv"}"#

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			guard let url = request.url, url.host == "capture.invalid" else { throw URLError(.badURL) }
			var status = 200
			let body: String
			switch (request.httpMethod, url.path) {
			case ("GET", "/api/v3/system/status"): body = #"{"appName":"Radarr","version":"7.1.2.11103"}"#
			case ("GET", "/api/v3/movie/7"):
				if moveRequested { movie = movie.replacingOccurrences(of: "/Archive/Solar", with: "/Films/Solar") }
				body = String(movie.dropLast()) + ",\"movieFile\":\(file)}"
			case ("GET", "/api/v3/movie"): body = "[\(movie)]"
			case ("GET", "/api/v3/movie/7/folder"): body = #"{"folder":"Solar"}"#
			case ("GET", "/api/v3/rename"):
				body = #"[{"movieId":7,"movieFileId":11,"existingPath":"Solar.mkv","newPath":"Solar Orchard (2026).mkv"}]"#
			case ("POST", "/api/v3/command"):
				status = 201
				body = #"{"id":8,"name":"RenameFiles","body":{"movieId":7,"files":[11]},"status":"failed"}"#
			case ("GET", "/api/v3/moviefile"): body = "[\(file)]"
			case ("GET", "/api/v3/credit"), ("GET", "/api/v3/extrafile"): body = "[]"
			case ("GET", "/api/v3/qualityprofile"): body = #"[{"id":1,"name":"HD"},{"id":2,"name":"Ultra HD"}]"#
			case ("GET", "/api/v3/tag"): body = #"[{"id":3,"label":"weekend"},{"id":4,"label":"family"}]"#
			case ("GET", "/api/v3/rootfolder"):
				body = #"[{"id":5,"path":"/Films","accessible":true},{"id":6,"path":"/Archive","accessible":true}]"#
			case ("GET", "/api/v3/filesystem"):
				body = url.query?.contains("Films") == true
					? #"{"directories":[],"files":[\#(file)]}"# : #"{"directories":[],"files":[]}"#
			case ("PUT", "/api/v3/movie/7"):
				guard let data = request.httpBody,
					var record = try JSONSerialization.jsonObject(with: data) as? [String: Any]
				else { throw URLError(.badURL) }
				record["tmdbId"] = 42
				record["movieFileId"] = 11
				record["title"] = "Solar Orchard"
				let encoded = try JSONSerialization.data(withJSONObject: record, options: .withoutEscapingSlashes)
				guard let updated = String(data: encoded, encoding: .utf8) else { throw URLError(.badServerResponse) }
				movie = updated
				moveRequested = url.query == "moveFiles=true"
				status = 202
				body = movie
			default: throw URLError(.unsupportedURL)
			}
			guard let reply = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
			else { throw URLError(.badServerResponse) }
			return (Data(body.utf8), reply)
		}
	}

	#Preview("Movie settings · move rolls back") { MovieSettingsCapture() }
	#Preview("Maintenance · open Refresh, rescan or rename") { MovieSettingsCapture() }
#endif
