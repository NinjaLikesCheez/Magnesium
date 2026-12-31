#if DEBUG
	import Common
	import RadarrAPI
	import SwiftUI

	/// Portable to the pre-removal base. Open Movie options or push a film on either revision.
	struct MovieRemovalCapture: View {
		@State private var session: RadarrSession

		init(partial: Bool = false) {
			_session = State(initialValue: RadarrSession(
				installationID: UUID(), store: InMemoryKeychain(), transport: RemovalFixture(partial: partial)))
		}

		var body: some View {
			if session.isConfigured {
				RadarrModule(session: session, defaults: .standard).root(name: "Blue Cinema", menu: AnyView(EmptyView()))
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

	private actor RemovalFixture: RadarrTransport {
		private struct Batch: Decodable {
			let movieIds: [Int]
			let deleteFiles, addImportExclusion: Bool
		}
		private let partial: Bool
		private var excluded = Set<Int>()
		private var movies = [
			7: #"{"id":7,"tmdbId":70,"title":"Harbor Lights","year":2025,"monitored":true,"hasFile":true,"path":"/A"}"#,
			8: #"{"id":8,"tmdbId":80,"title":"Solar Orchard","year":2026,"monitored":false,"hasFile":false,"path":"/B"}"#,
			9: #"{"id":9,"tmdbId":90,"title":"Winter Atlas","year":2024,"monitored":true,"hasFile":false,"path":"/C"}"#,
		]

		init(partial: Bool) { self.partial = partial }

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			guard let url = request.url, url.host == "capture.invalid",
				let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
			else { throw URLError(.badURL) }
			let body: String
			switch (request.httpMethod, url.path) {
			case ("GET", "/api/v3/system/status"): body = #"{"appName":"Radarr","version":"7.1.2.11103"}"#
			case ("GET", "/api/v3/rootfolder"):
				body = #"[{"id":1,"path":"/","accessible":true}]"#
			case ("GET", "/api/v3/movie"):
				body = "[" + movies.keys.sorted().compactMap { movies[$0] }.joined(separator: ",") + "]"
			case ("GET", "/api/v3/moviefile") where url.query == "movieId=7":
				body = #"[{"id":31,"movieId":7,"size":1400000000}]"#
			case ("GET", "/api/v3/moviefile"), ("GET", "/api/v3/credit"), ("GET", "/api/v3/extrafile"): body = "[]"
			case ("GET", "/api/v3/exclusions/paged"):
				let rows = excluded.sorted().map { "{\"id\":\($0),\"tmdbId\":\($0 * 10)}" }.joined(separator: ",")
				body = "{\"page\":1,\"pageSize\":250,\"totalRecords\":\(excluded.count),\"records\":[\(rows)]}"
			case ("DELETE", "/api/v3/movie/editor"):
				let batch = try JSONDecoder().decode(Batch.self, from: request.httpBody ?? Data())
				for id in batch.movieIds.prefix(partial ? 1 : batch.movieIds.count) {
					movies[id] = nil
					if batch.addImportExclusion { excluded.insert(id) }
				}
				if partial { throw URLError(.timedOut) }
				body = "{}"
			default:
				guard let id = Int(url.lastPathComponent), let movie = movies[id], url.path == "/api/v3/movie/\(id)"
				else { throw URLError(.unsupportedURL) }
				if request.httpMethod == "DELETE" {
					movies[id] = nil
					if url.query?.contains("addImportExclusion=true") == true { excluded.insert(id) }
					body = ""
				} else { body = movie }
			}
			return (Data(body.utf8), response)
		}
	}

	#Preview("Movie removal") { MovieRemovalCapture() }
	#Preview("Partial movie removal") { MovieRemovalCapture(partial: true) }
#endif
