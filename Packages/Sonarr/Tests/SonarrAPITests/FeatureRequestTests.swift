import Foundation
import SonarrAPI
import Testing

@Suite struct FeatureRequestTests {
	private func client(
		reply: String = "", check: @escaping @Sendable (URLRequest, URL) throws -> Void
	) throws -> Client {
		try Client(
			address: "https://example.invalid", key: { UUID().uuidString },
			transport: { request in
				let url = try #require(request.url)
				try check(request, url)
				let response = try #require(
					HTTPURLResponse(url: url, statusCode: reply.isEmpty ? 204 : 200, httpVersion: nil, headerFields: nil))
				return (Data(reply.utf8), response)
			})
	}

	@Test(arguments: [true, false], [true, false])
	func queueActions(bulk: Bool, remove: Bool) async throws {
		let api = try client { request, url in
			let base = remove ? "/api/v3/queue/" : "/api/v3/queue/grab/"
			#expect(url.path == base + (bulk ? "bulk" : "9"))
			#expect(request.httpMethod == (remove ? "DELETE" : "POST"))
			if bulk {
				let data = try #require(request.httpBody)
				let body = try JSONDecoder().decode(SonarrV3.QueueBulkResource.self, from: data)
				#expect(body.ids == [4, 9])
			} else {
				#expect(request.httpBody == nil)
			}
			if remove {
				let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
				#expect(query.count == 4)
				#expect(query.contains(URLQueryItem(name: "removeFromClient", value: "true")))
				#expect(query.contains(URLQueryItem(name: "changeCategory", value: "false")))
				#expect(query.contains(URLQueryItem(name: "blocklist", value: "true")))
				#expect(query.contains(URLQueryItem(name: "skipRedownload", value: "true")))
			} else {
				#expect(url.query == nil)
			}
		}
		let json = #"[{"id":9,"status":"delay"},{"id":4,"status":"delay"}]"#
		let rows = try JSONDecoder().decode([QueueEntry].self, from: Data(json.utf8))
		var change = QueueChange()
		change.method = .remove
		change.block = .only
		try await api.applyQueue(bulk ? rows + [rows[0]] : [rows[0]], removal: remove ? change : nil)
	}

	@Test func downloadHistoryHasOneScopedID() async throws {
		let page = #"{"page":1,"pageSize":30,"totalRecords":0,"records":[]}"#
		let api = try client(reply: page) { _, url in
			let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
			#expect(query.filter { $0.name == "downloadId" }.map(\.value) == ["abc+def"])
			#expect(url.absoluteString.contains("abc%2Bdef"))
		}
		var filter = HistoryFilter()
		filter.download = "different"
		_ = try await api.history(.download("abc+def"), filter: filter, page: 1)
	}

	@Test(arguments: [true, false])
	func pushReleaseUsesOneLink(magnet: Bool) async throws {
		let link = magnet ? "magnet:?xt=urn:example" : "https://example.invalid/file"
		let api = try client(reply: #"[{"approved":true}]"#) { request, _ in
			let data = try #require(request.httpBody)
			let body = try JSONDecoder().decode(Wire.self, from: data)
			#expect(body["magnetUrl"] == (magnet ? .text(link) : .null))
			#expect(body["downloadUrl"] == (magnet ? .null : .text(link)))
			#expect(body["protocol"].string == (magnet ? "torrent" : "usenet"))
			#expect(body["indexerId"].integer == 3)
			#expect(body["downloadClientId"].integer == 7)
			#expect(body["publishDate"].string.hasPrefix("1970-01-01T00:00:00"))
		}
		var draft = ExternalRelease()
		draft.link = link
		draft.torrent = magnet
		draft.published = Date(timeIntervalSince1970: 0)
		draft.title = "Example"
		draft.indexer = 3
		draft.client = 7
		let result = try await api.pushRelease(draft)
		#expect(result == .approved)
	}
}
