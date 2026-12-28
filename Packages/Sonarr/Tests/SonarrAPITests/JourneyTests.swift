import Foundation
import SonarrAPI
import Testing

private actor Installation {
	enum Stage { case empty, added, monitored, searching, searched, failed, grabbed, importing, done }
	private var stage = Stage.empty
	let name: String
	private var waiting: CheckedContinuation<Void, Never>?
	init(_ name: String) { self.name = name }

	nonisolated func client(key: String? = nil) throws -> Client {
		try Client(
			address: "https://\(name).invalid", key: { key ?? self.name },
			transport: { request in
				let url = try #require(request.url)
				let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
				let json = try await self.route(request, url)
				return (Data(json.utf8), response)
			})
	}

	func advance() throws {
		switch stage {
		case .searching: stage = .searched
		case .importing: stage = .done
		default: throw Failure.invalidResponse
		}
		waiting?.resume()
		waiting = nil
	}

	private var show: String {
		#"{"id":4,"title":"\#(name)","monitored":true,"tvdbId":44,"path":"/TV/\#(name)"}"#
	}

	private func route(_ request: URLRequest, _ url: URL) async throws -> String {
		guard url.host == "\(name).invalid", request.value(forHTTPHeaderField: "X-Api-Key") == name else {
			throw Failure.login
		}
		let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
		let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data("{}".utf8)) as? [String: Any] ?? [:]
		let path = url.path
		switch (request.httpMethod, path) {
		case ("GET", "/api/v3/system/status"): return #"{"appName":"Sonarr","version":"4.0"}"#
		case ("GET", "/api/v3/series/lookup"):
			return #"[{"title":"\#(name)","tvdbId":44,"folder":"Sky","titleSlug":"sky"}]"#
		case ("GET", "/api/v3/series"):
			guard query.isEmpty || query.contains(.init(name: "tvdbId", value: "44")) else { throw Failure.invalidResponse }
			return stage == .empty ? "[]" : "[\(show)]"
		case ("POST", "/api/v3/series") where stage == .empty && body["tvdbId"] as? Int == 44:
			stage = .added
			return show
		case ("PUT", "/api/v3/episode/monitor")
		where stage == .added && body["episodeIds"] as? [Int] == [7] && body["monitored"] as? Bool == true:
			stage = .monitored
			return "[]"
		case ("POST", "/api/v3/command"): return try submit(body)
		case ("GET", "/api/v3/command/9") where stage == .searching || stage == .searched:
			if stage == .searching {
				guard waiting == nil else { throw Failure.invalidResponse }
				await withCheckedContinuation { waiting = $0 }
			}
			return #"{"id":9,"name":"EpisodeSearch","status":"completed"}"#
		case ("GET", "/api/v3/command/10") where stage == .done:
			return #"{"id":10,"name":"ManualImport","status":"completed"}"#
		case ("GET", "/api/v3/release") where stage == .searched && query.contains(.init(name: "episodeId", value: "7")):
			return """
				[{"title":"Sky","guid":"bad","indexerId":1,"downloadAllowed":true},
				{"title":"Sky","guid":"good","indexerId":1,"downloadAllowed":true}]
				"""
		case ("POST", "/api/v3/release") where body["episodeId"] as? Int == 7 && body["indexerId"] as? Int == 1:
			return try grab(body["guid"] as? String)
		case ("GET", "/api/v3/queue") where stage == .grabbed:
			return
				#"{"page":1,"pageSize":30,"totalRecords":1,"records":[{"id":2,"seriesId":4,"episodeId":7,"downloadId":"abc"}]}"#
		case ("GET", "/api/v3/manualimport")
		where stage == .grabbed && query.contains(.init(name: "downloadId", value: "abc")):
			return """
				[{"path":"/drop/show.mkv","series":\(show),"downloadId":"abc","seasonNumber":1,
				"episodes":[{"id":7,"seasonNumber":1,"episodeNumber":1,"monitored":true,"hasFile":false}],
				"languages":[{"id":1,"name":"English"}],"quality":{"quality":{"id":2,"name":"HD"}}},
				{"path":"/drop/other.mkv","rejections":[{"reason":"No match"}]}]
				"""
		case ("GET", "/api/v3/episode") where stage == .done && query.contains(.init(name: "seriesId", value: "4")):
			return #"[{"id":7,"seasonNumber":1,"episodeNumber":1,"monitored":true,"hasFile":true,"episodeFileId":32}]"#
		case ("GET", "/api/v3/episodefile") where stage == .done && query.contains(.init(name: "seriesId", value: "4")):
			return #"[{"id":32,"relativePath":"show.mkv","size":100}]"#
		default: throw Failure.invalidResponse
		}
	}

	private func grab(_ guid: String?) throws -> String {
		if stage == .searched && guid == "bad" {
			stage = .failed
			throw Failure.server(409)
		}
		guard stage == .failed && guid == "good" else { throw Failure.invalidResponse }
		stage = .grabbed
		return "{}"
	}
	private func submit(_ body: [String: Any]) throws -> String {
		if stage == .monitored, body["name"] as? String == "EpisodeSearch", body["episodeIds"] as? [Int] == [7] {
			stage = .searching
			return #"{"id":9,"name":"EpisodeSearch","status":"queued"}"#
		}
		guard stage == .grabbed, body["name"] as? String == "ManualImport",
			let files = body["files"] as? [[String: Any]], files.count == 1,
			files[0]["episodeIds"] as? [Int] == [7], files[0]["seriesId"] as? Int == 4,
			files[0]["downloadId"] as? String == "abc", files[0]["path"] as? String == "/drop/show.mkv"
		else { throw Failure.invalidResponse }
		stage = .importing
		return #"{"id":10,"name":"ManualImport","status":"queued"}"#
	}
}

private func addShow(_ client: Client, name: String) async throws -> Series {
	_ = try await client.probe()
	let hits = try await client.lookup(name)
	let hit = try #require(hits.first)
	var options = AddPreferences()
	options.profileID = 8
	options.missing = false
	options.upgrades = false
	return try await client.add(AddRequest(hit: hit, options: options, type: "standard", root: "/TV"))
}

@Test func twoInstallationsThroughFileImport() async throws {
	let home = Installation("home")
	let away = Installation("away")
	let client = try home.client()
	let other = try away.client()
	await #expect(throws: Failure.login) { try await home.client(key: "away").probe() }
	let show = try await addShow(client, name: "home")
	await #expect(throws: Failure.invalidResponse) { try await client.submit(.episodes([7])) }
	await #expect(throws: Failure.invalidResponse) {
		try await client.monitor(seriesID: show.id, change: .episodes([8], true))
	}
	try await client.monitor(seriesID: show.id, change: .episodes([7], true))
	let job = try await client.submit(.episodes([7]))
	#expect(job.pending)
	async let completion = client.command(job.id)
	let collision: Series
	do { collision = try await addShow(other, name: "away") } catch { try await home.advance(); throw error }
	#expect(collision.id == show.id && collision.title != show.title)
	try await home.advance()
	let result = try await completion
	#expect(!result.pending)
	let scope = ReleaseScope.episode(show.id, 7)
	let rows = try await client.releases(scope)
	try #require(rows.count == 2)
	await #expect(throws: Failure.server(409)) { try await client.grab(rows[0], scope: scope, options: GrabOptions()) }
	try await client.grab(rows[1], scope: scope, options: GrabOptions())
	await #expect(throws: Failure.invalidResponse) {
		try await client.grab(rows[1], scope: scope, options: GrabOptions())
	}
	let queue = try await client.queue(QueueFilter(), page: 1)
	let download = try #require(queue.records.first?.downloadId)
	let files = try await client.preview(.download(download, nil), filterExisting: true)
	try #require(files.count == 2)
	#expect(files[1].blocked)
	await #expect(throws: Failure.invalidResponse) { try await client.manualImport(files, mode: .auto) }
	let importing = try await client.manualImport([files[0]], mode: .auto)
	try await home.advance()
	let finished = try await client.command(importing.id)
	#expect(!finished.pending)
	let reopened = try home.client()
	let episodes = try await reopened.episodes(show.id)
	let episode = try #require(episodes.first)
	let index = try await reopened.files(show.id)
	#expect(index.file(for: episode)?.relativePath == "show.mkv")
	let library = try await other.series()
	#expect(library.map(\.title) == ["away"])
}
