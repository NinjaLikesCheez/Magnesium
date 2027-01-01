import Foundation
import Testing

@testable import TautulliAPI

@Suite struct AnalyticsTests {
	private func client(_ reply: @escaping @Sendable ([String: String]) -> String) throws -> TautulliClient {
		let server = try Connection(address: "https://example.invalid", apiKey: "synthetic")
		return TautulliClient(connection: server) { request in
			let url = try #require(request.url)
			let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
			var parameters = [String: String]()
			for item in items { parameters[item.name] = item.value }
			let body = #"{"response":{"result":"success","data":\#(reply(parameters))}}"#
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (Data(body.utf8), response)
		}
	}

	@Test func tiesAndRepeats() async throws {
		let service = try client { params in
			#expect(params["cmd"] == "get_home_stats")
			#expect(params["stat_id"] == "popular_tv")
			#expect(params["time_range"] == "7")
			#expect(params["section_id"] == "9")
			#expect(params["grouping"] == "0")
			return #"""
				{"stat_id":"popular_tv","rows":[
				{"title":"A","users_watched":"2","total_plays":6,"grandparent_rating_key":55},
				{"title":"B","users_watched":2,"total_plays":"4","grandparent_rating_key":"56"}]}
				"""#
		}
		let rows = try await service.rankings(.popularTV, days: 7, library: "9", duration: false)
		#expect(rows.map(\.viewers) == [2, 2])
		#expect(rows.map(\.plays) == [6, 4])
		let drill = try #require(rows.first).history(card: .popularTV, library: "9", days: 7)
		#expect(drill.parent == "55")
		#expect(drill.query.library == "9")
	}

	@Test func emptyAndUnsupported() async throws {
		let service = try client { params in
			#expect(params["stats_type"] == "duration")
			return #"{"stat_id":"top_users","stat_type":"total_duration","rows":[]}"#
		}
		let rows = try await service.rankings(.users, days: 30, library: "", duration: true)
		#expect(rows.isEmpty)
		await #expect(throws: TautulliError.malformed) {
			_ = try await service.rankings(.movies, days: 30, library: "", duration: true)
		}
	}

	@Test func missingAndZeroAcrossDST() async throws {
		let service = try client { params in
			#expect(params["cmd"] == "get_plays_by_stream_type")
			#expect(params["section_id"] == nil)
			return #"""
				{"categories":["2026-03-07","2026-03-08","2026-03-10","2026-03-11"],
				"series":[{"name":"Direct Stream","data":[0,"3",null]}]}
				"""#
		}
		let graph = try await service.analyticsGraph(.decisions, days: 7)
		let points = graph.points(series: 0)
		#expect(points.map(\.value) == [0, 3, nil, nil])
		let point = try #require(points.first { $0.value == 3 })
		let drill = AnalyticsHistory(graph: .decisions, point: point, days: 7)
		#expect(drill.query.day == "2026-03-08")
		#expect(drill.query.decision == "copy")
	}

	@Test func scopedHistoryKeepsServerDatesAndGrandparent() async throws {
		let service = try client { params in
			switch params["cmd"] {
			case "get_home_stats":
				return #"{"stat_id":"top_tv","rows":[{"rating_key":"55","total_duration":"1800"}]}"#
			case "get_plays_by_date":
				return #"{"categories":["2026-03-08","2026-03-09"],"series":[]}"#
			default:
				#expect(params["cmd"] == "get_history")
				#expect(params["start_date"] == "2026-03-08,2026-03-09")
				#expect(params["section_id"] == "9")
				#expect(params["grandparent_rating_key"] == "55")
				#expect(params["rating_key"] == nil)
				#expect(params["start"] == "25")
				return #"{"data":[]}"#
			}
		}
		let rows = try await service.rankings(.television, days: 7, library: "9", duration: true)
		let row = try #require(rows.first)
		#expect(row.seconds == 1800)
		let scope = row.history(card: .television, library: "9", days: 7)
		let resolved = try await scope.resolved(client: service)
		_ = try await service.analyticsHistory(resolved, start: 25)
	}

	@Test func monthUsesServerCalendarAndGraphLabelsAreNotIDs() async throws {
		let service = try client { params in
			#expect(params["time_range"] == "12")
			return #"{"categories":["Feb 2024"],"series":[{"name":"Movies","data":[3]}]}"#
		}
		let data = try await service.analyticsGraph(.months, days: 7)
		let point = try #require(data.points(series: 0).first)
		let month = AnalyticsHistory(graph: .months, point: point, days: 7)
		#expect(month.query.day.split(separator: ",").count == 29)
		#expect(month.query.day.hasSuffix("2024-02-29"))
		#expect(month.query.media == "movie")
		let label = AnalyticsPoint(id: 0, category: "123", series: "Transcode", value: 4)
		let viewer = AnalyticsHistory(graph: .viewerDecisions, point: label, days: 7)
		#expect(viewer.unsupported)
		#expect(viewer.query.user.isEmpty)
		#expect(viewer.query.decision == "transcode")
	}

	@Test func midnightPeakIsNotASum() async throws {
		let service = try client { params in
			if params["cmd"] == "get_history" {
				#expect(params["start_date"] == "2026-11-01")
				#expect(params["transcode_decision"] == nil)
				return #"{"data":[]}"#
			}
			#expect(params["cmd"] == "get_concurrent_streams_by_stream_type")
			#expect(params["y_axis"] == nil)
			return #"""
				{"categories":["2026-10-31","2026-11-01"],"series":[
				{"name":"Direct Play","data":[1,2]}, {"name":"Max. Concurrent Streams","data":[2,2]}]}
				"""#
		}
		let graph = try await service.analyticsGraph(.concurrency, days: 7)
		let point = try #require(graph.points(series: 1).last)
		#expect(point.value == 2)
		let drill = AnalyticsHistory(graph: .concurrency, point: point, days: 7)
		#expect(drill.peak)
		_ = try await service.analyticsHistory(drill, start: 0)
	}
}
