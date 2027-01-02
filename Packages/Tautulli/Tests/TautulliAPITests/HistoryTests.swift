import Foundation
import Testing

@testable import TautulliAPI

@Suite struct HistoryTests {
	private func client(_ inspect: @escaping @Sendable (URL) -> String) throws -> TautulliClient {
		let server = try Connection(address: "https://example.invalid/proxy", apiKey: "synthetic")
		return TautulliClient(connection: server) { request in
			let url = try #require(request.url)
			let data = inspect(url)
			let body = #"{"response":{"result":"success","data":\#(data)}}"#
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(body.utf8), response)
		}
	}

	@Test func scopedServerSearch() async throws {
		let service = try client { url in
			#expect(url.query?.contains("search=A%2BB%20%26%20C") == true)
			#expect(url.query?.contains("start=25") == true)
			#expect(url.query?.contains("rating_key=101") == true)
			#expect(url.query?.contains("include_activity=0") == true)
			#expect(url.query?.contains("start_date=2026-03-08") == true)
			return #"{"recordsFiltered":"26","data":[{"row_id":"81","rating_key":101,"user_is_archived":1}]}"#
		}
		var query = HistoryQuery(ratingKey: "101")
		query.day = "2026-03-08"
		query.search = "A+B & C"
		let results = try await service.history(query, start: 25)
		#expect(results.count == 26)
		let play = try #require(results.rows.first)
		#expect(play.archived)
		#expect(play.title == "Unavailable item")
		let details = try client { url in
			#expect(url.query?.contains("row_id=81") == true)
			#expect(url.query?.contains("session_key") == false)
			return #"{"transcode_hw_decoding":1,"stream_bitrate":"3440"}"#
		}
		let result = try await details.historicalDetails(play)
		#expect(result.hardwareDecode == "Yes")
		#expect(result.playbackBitrate == 3440)
	}

	@Test func parentHistoryRequiresRelationship() async throws {
		let service = try client { url in
			#expect(url.query?.contains("grandparent_rating_key=12") == true)
			return #"{"data":[{"row_id":3,"rating_key":9,"grandparent_rating_key":12}]}"#
		}
		let page = try await service.history(HistoryQuery(ratingKey: "12", kind: "show"), start: 0)
		#expect(page.rows.first?.ratingKey == "9")
		let other = try client { _ in #"{"data":[{"row_id":3,"rating_key":9,"parent_rating_key":14}]}"# }
		await #expect(throws: TautulliError.malformed) {
			_ = try await other.history(HistoryQuery(ratingKey: "12", kind: "album"), start: 0)
		}
	}

	@Test func mismatchedCandidateRejected() async throws {
		let service = try client { _ in #"{"data":[{"row_id":3,"rating_key":"other"}]}"# }
		await #expect(throws: TautulliError.malformed) {
			_ = try await service.history(HistoryQuery(ratingKey: "101"), start: 0)
		}
	}
}
