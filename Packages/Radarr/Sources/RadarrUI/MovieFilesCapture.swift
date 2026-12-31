#if DEBUG
	import Common
	import RadarrAPI
	import SwiftUI

	/// Portable to the base: push the same synthetic detail and scroll to Movie file.
	struct MovieFilesCapture: View {
		@State private var session = RadarrSession(
			installationID: UUID(), store: InMemoryKeychain(), transport: FileFixture())

		var body: some View {
			NavigationStack {
				if let covers = session.covers {
					NavigationLink("Harbor Lights") {
						MovieDetail(id: 7, session: session, covers: covers, name: "Blue Cinema")
					}
					.navigationTitle("Movies")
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

	private actor FileFixture: RadarrTransport {
		private var rows = [
			31: #"""
				{"id":31,"movieId":7,"relativePath":"Harbor.mkv","size":1480000000,"edition":"Theatrical",
				"quality":{"quality":{"id":4,"name":"HD"}},"languages":[{"id":1,"name":"English"}],"indexerFlags":0}
				"""#,
			32: #"""
				{"id":32,"movieId":7,"relativePath":"Harbor Extended.mkv","size":2100000000,"edition":"Extended",
				"quality":{"quality":{"id":5,"name":"Full HD"}},"languages":[{"id":2,"name":"French"}],"indexerFlags":0}
				"""#,
		]

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			guard let url = request.url, url.host == "capture.invalid" else { throw URLError(.badURL) }
			let body: String
			var status = 200
			switch (request.httpMethod, url.path) {
			case ("GET", "/api/v3/system/status"): body = #"{"appName":"Radarr","version":"7.1.2.11103"}"#
			case ("GET", "/api/v3/movie/7"):
				body = #"""
					{"id":7,"title":"Harbor Lights","year":2025,"tmdbId":70,"monitored":true,"hasFile":\#(!rows.isEmpty)}
					"""#
			case ("GET", "/api/v3/moviefile"):
				body = "[" + rows.keys.sorted().compactMap { rows[$0] }.joined(separator: ",") + "]"
			case ("GET", "/api/v3/credit"): body = "[]"
			case ("GET", "/api/v3/extrafile"): body = #"[{"movieId":7,"relativePath":"Trailer.mp4","type":"trailer"}]"#
			case ("GET", "/api/v3/qualitydefinition"):
				body = #"[{"quality":{"id":4,"name":"HD"}},{"quality":{"id":5,"name":"Full HD"}}]"#
			case ("GET", "/api/v3/language"): body = #"[{"id":1,"name":"English"},{"id":2,"name":"French"}]"#
			case ("DELETE", "/api/v3/moviefile/bulk"):
				rows[31] = nil
				throw URLError(.timedOut)
			default:
				guard let id = Int(url.lastPathComponent), url.path == "/api/v3/moviefile/\(id)", let row = rows[id]
				else { throw URLError(.unsupportedURL) }
				if request.httpMethod == "DELETE" {
					rows[id] = nil
					body = ""
				} else {
					guard request.httpMethod == "PUT", let data = request.httpBody,
						let update = try JSONSerialization.jsonObject(with: data) as? [String: Any],
						var file = try JSONSerialization.jsonObject(with: Data(row.utf8)) as? [String: Any]
					else { throw URLError(.badURL) }
					file.merge(update) { _, value in value }
					let encoded = try JSONSerialization.data(withJSONObject: file)
					guard let json = String(data: encoded, encoding: .utf8) else { throw URLError(.badServerResponse) }
					body = json
					rows[id] = body
					status = 202
				}
			}
			guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
			else { throw URLError(.badURL) }
			return (Data(body.utf8), response)
		}
	}

	#Preview("Manage files · partial bulk deletion") { MovieFilesCapture() }
#endif
