#if DEBUG
	import Common
	import RadarrAPI
	import SwiftUI

	/// Standalone fixture: also usable on the queue-only base, without copying any feature code.
	struct HistoryCapture: View {
		@State private var session: RadarrSession

		init(loseReply: Bool = false) {
			_session = State(initialValue: RadarrSession(
				installationID: UUID(), store: InMemoryKeychain(), transport: CaptureTransport(loseReply: loseReply)))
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

	private actor CaptureTransport: RadarrTransport {
		private let loseReply: Bool
		private var failed = false
		private var blocked = [13, 12, 11]
		private let movie = #"{"id":7,"title":"Solar Orchard","year":2026,"monitored":true,"hasFile":false}"#

		init(loseReply: Bool) { self.loseReply = loseReply }

		func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
			guard let url = request.url, url.host == "capture.invalid",
				let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
			else { throw URLError(.badURL) }
			let body: String
			switch (request.httpMethod, url.path) {
			case ("GET", "/api/v3/system/status"): body = #"{"appName":"Radarr","version":"7.1.2.11103"}"#
			case ("GET", "/api/v3/movie"): body = "[\(movie)]"
			case ("GET", "/api/v3/movie/7"): body = movie
			case ("GET", "/api/v3/moviefile"), ("GET", "/api/v3/credit"), ("GET", "/api/v3/extrafile"): body = "[]"
			case ("GET", "/api/v3/queue"): body = page([])
			case ("GET", "/api/v3/blocklist"):
				body = page(blocked.map(release))
			case ("GET", "/api/v3/blocklist/movie") where url.query == "movieId=7":
				body = "[" + blocked.filter { $0 != 12 }.map(release).joined(separator: ",") + "]"
			case ("DELETE", "/api/v3/blocklist/bulk"):
				guard let data = request.httpBody,
					let ids = try JSONDecoder().decode([String: [Int]].self, from: data)["ids"]
				else { throw URLError(.badURL) }
				blocked.removeAll { ids.contains($0) && (!loseReply || $0 != 11) }
				if loseReply { throw URLError(.timedOut) }
				body = "{}"
			case ("DELETE", let path) where path.hasPrefix("/api/v3/blocklist/"):
				blocked.removeAll { String($0) == url.lastPathComponent }
				body = ""
			case ("GET", "/api/v3/history"):
				var events = [event(9, "grabbed"), event(7, "downloadFolderImported"), event(6, "movieFileDeleted")]
				if failed { events.insert(event(10, "downloadFailed"), at: 0) }
				if url.query?.contains("movieIds=") != true {
					events.insert(#"{"id":8,"eventType":"downloadIgnored","sourceTitle":"Harbor"}"#, at: 1)
				}
				body = page(events)
			case ("POST", "/api/v3/history/failed/9") where !failed:
				failed = true
				if loseReply { throw URLError(.timedOut) }
				body = "{}"
			default: throw URLError(.unsupportedURL)
			}
			return (Data(body.utf8), response)
		}

		private func release(_ id: Int) -> String {
			if id == 12 {
				return """
					{"id":12,"sourceTitle":"Harbor","date":"2026-03-11T12:15:00Z","indexer":"Atlas",
					 "message":"Download failed"}
					"""
			}
			return """
				{"id":\(id),"movieId":7,"movie":\(movie),"sourceTitle":"Solar Orchard · \(id == 13 ? "HD" : "SD")",
				 "date":"2026-03-\(id)T09:30:00Z","indexer":"Aurora","protocol":"usenet",
				 "message":"\(id == 13 ? "Missing articles" : "Archive could not be unpacked")"}
				"""
		}

		private func page(_ events: [String]) -> String {
			"""
			{"page":1,"pageSize":50,"totalRecords":\(events.count),"records":[\(events.joined(separator: ","))]}
			"""
		}

		private func event(_ id: Int, _ type: String) -> String {
			"""
			{"id":\(id),"movieId":7,"movie":\(movie),"downloadId":"\(id >= 9 ? "A" : "B")","eventType":"\(type)",
			 "date":"2026-03-12T10:\(id + 10):00Z","data":{"reason":"Upgrade"},"sourceTitle":"Solar Orchard · HD"}
			"""
		}
	}

	#Preview("Blocklist · partial removal") { HistoryCapture(loseReply: true) }
	#Preview("History") { HistoryCapture() }
	#Preview("History · lost reply") { HistoryCapture(loseReply: true) }
#endif
