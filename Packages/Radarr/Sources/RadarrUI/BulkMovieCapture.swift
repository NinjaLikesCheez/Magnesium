#if DEBUG
	import Common
	import RadarrAPI
	import SwiftUI

	/// Copy this file alone to the base. Compare Movies → Movie options, then on head
	/// select the first two films and change the root to Archive. Only the first move succeeds.
	struct BulkMovieCapture: View {
		@State private var session = RadarrSession(
			installationID: UUID(), store: InMemoryKeychain(), transport: BulkCaptureTransport())

		var body: some View {
			NavigationStack {
				if session.isConfigured {
					Movies(session: session, name: "Blue Cinema", defaults: .standard)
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

	private actor BulkCaptureTransport: RadarrTransport {
		private var archive = false
		private let titles = ["Amber Sky", "Blue Horizon", "Solar Orchard", "Winter Light"]

		private func root(_ id: Int) -> String { archive && id == 1 ? "Archive" : "Films" }

		private func file(_ id: Int) -> String {
			"""
			{"movieId":\(id),"id":\(id),"relativePath":"Feature.mkv","size":1500000000,
			"path":"/\(root(id))/Film\(id)/Feature.mkv"}
			"""
		}

		private func movie(_ id: Int) -> String {
			"""
			{"id":\(id),"title":"\(titles[id - 1])","year":\(2020 + id),"tmdbId":\(30 + id),
			"monitored":\(id.isMultiple(of: 2)),"hasFile":true,"movieFileId":\(id),"movieFile":\(file(id)),
			"qualityProfileId":\(1 + id % 2),"minimumAvailability":"released","tags":[\(1 + id % 2)],
			"rootFolderPath":"/\(root(id))","path":"/\(root(id))/Film\(id)"}
			"""
		}

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			guard let url = request.url, url.host == "capture.invalid" else { throw URLError(.badURL) }
			let query = url.query?.removingPercentEncoding ?? ""
			let ids = 1...titles.count
			let body: String
			switch (request.httpMethod, url.lastPathComponent) {
			case ("GET", "status"): body = #"{"appName":"Radarr","version":"7.1.2.11103"}"#
			case ("GET", "movie"): body = "[" + ids.map { movie($0) }.joined(separator: ",") + "]"
			case ("GET", "qualityprofile"): body = #"[{"id":1,"name":"HD"},{"id":2,"name":"Ultra HD"}]"#
			case ("GET", "tag"): body = #"[{"id":1,"label":"weekend"},{"id":2,"label":"family"}]"#
			case ("GET", "rootfolder"):
				body = #"[{"id":1,"path":"/Films","accessible":true},{"id":2,"path":"/Archive","accessible":true}]"#
			case ("GET", "folder"): body = #"{"folder":"Film\#(url.deletingLastPathComponent().lastPathComponent)"}"#
			case ("GET", "moviefile"):
				guard let id = ids.first(where: { query == "movieId=\($0)" }) else { throw URLError(.badURL) }
				body = "[\(file(id))]"
			case ("GET", "filesystem"):
				let files = ids.first { query.contains("/Film\($0)/") }.map { file($0) } ?? ""
				body = #"{"directories":[],"files":[\#(files)]}"#
			case ("PUT", "editor"):
				struct Edit: Decodable { let movieIds: [Int]; let rootFolderPath: String? }
				let edit = try JSONDecoder().decode(Edit.self, from: request.httpBody ?? Data())
				archive = edit.movieIds.contains(1) && edit.rootFolderPath == "/Archive"
				throw URLError(.timedOut)
			default:
				guard request.httpMethod == "GET", let id = Int(url.lastPathComponent), ids.contains(id)
				else { throw URLError(.unsupportedURL) }
				body = movie(id)
			}
			guard let reply = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
			else { throw URLError(.badServerResponse) }
			return (Data(body.utf8), reply)
		}
	}

	#Preview("Bulk movies · partial move") { BulkMovieCapture() }
#endif
