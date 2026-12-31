#if DEBUG
	import Common
	import RadarrAPI
	import SwiftUI

	/// Copy this file alone to the base. Compare Movies → Movie options on both revisions.
	/// On head open Import Library, choose HD and match the two Harbor folders to different years.
	struct LibraryImportCapture: View {
		@State private var session = RadarrSession(
			installationID: UUID(), store: InMemoryKeychain(), transport: LibraryCaptureServer())
		@State private var defaults = UserDefaults(suiteName: UUID().uuidString)

		var body: some View {
			if session.isConfigured, let defaults {
				NavigationStack {
					Movies(session: session, name: "Blue Cinema", defaults: defaults)
				}.environment(\.radarrName, "Blue Cinema")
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

	#Preview("Existing library") { LibraryImportCapture() }

	private actor LibraryCaptureServer: RadarrTransport {
		private var saved: [String] = []
		private var paths = Set<String>()

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			guard let url = request.url, url.host == "capture.invalid",
				let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
			else { throw URLError(.badURL) }
			let body: String
			switch (request.httpMethod, url.path) {
			case ("GET", "/api/v3/system/status"): body = #"{"appName":"Radarr","version":"7.1.2.11103"}"#
			case ("GET", "/api/v3/movie"):
				let existing = #"{"id":9,"tmdbId":9,"title":"Harbor","year":1989,"path":"/Films/Harbor (1989)"}"#
				body = "[" + ([existing] + saved).joined(separator: ",") + "]"
			case ("GET", "/api/v3/qualityprofile"): body = #"[{"id":7,"name":"HD"}]"#
			case ("GET", "/api/v3/rootfolder"):
				let names = ["Harbor (1954)", "Harbor (2024)", "Unknown"]
				let folders = names.filter { !paths.contains("/Films/" + $0) }.map {
					#"{"name":"\#($0)","path":"/Films/\#($0)"}"#
				}.joined(separator: ",")
				body = #"[{"id":1,"path":"/Films","accessible":true,"unmappedFolders":[\#(folders)]}]"#
			case ("GET", "/api/v3/movie/lookup"):
				body =
					url.query?.contains("Harbor") == true
					? #"""
					[{"title":"Harbor","year":1954,"tmdbId":1},{"title":"Harbor","year":2024,"tmdbId":2},
					{"title":"Harbor","year":1989,"tmdbId":9}]
					"""# : "[]"
			case ("POST", "/api/v3/movie/import"):
				guard let data = request.httpBody, let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
				else { throw URLError(.badServerResponse) }
				var added: [String] = []
				for var row in rows {
					guard let path = row["path"] as? String, let id = row["tmdbId"] as? Int else { continue }
					row["id"] = id
					row["title"] = "Harbor"
					row["year"] = id == 1 ? 1954 : 2024
					let encoded = try JSONSerialization.data(withJSONObject: row)
					guard let json = String(data: encoded, encoding: .utf8) else { throw URLError(.badServerResponse) }
					paths.insert(path)
					added.append(json)
				}
				saved += added
				body = "[" + added.joined(separator: ",") + "]"
			default: throw URLError(.unsupportedURL)
			}
			return (Data(body.utf8), response)
		}
	}
#endif
