import Foundation
import Testing

@testable import RadarrAPI

@Suite struct ReleaseGrabClientTests {
	private let report = """
		{"guid":"opaque+1","indexerId":3,"mappedMovieId":7,"title":"Orbit","indexer":"North",
		 "quality":{"quality":{"id":4,"name":"HD"},"revision":{"version":2,"real":0,"isRepack":true}},
		 "languages":[{"id":1,"name":"English"}],"downloadUrl":"private","rejected":true}
		"""

	@Test func onlyConsistentMovieMappingsSurviveInPriorityOrder() async throws {
		let raw = """
			[{"guid":"shared","indexerId":1,"mappedMovieId":7},
			 {"guid":"shared","indexerId":2,"mappedMovieId":7},
			 {"guid":"missingFirst","indexerId":1},
			 {"guid":"missingLast","indexerId":1,"mappedMovieId":7},
			 {"guid":"shared","indexerId":1,"mappedMovieId":8},
			 {"guid":"unmatched","indexerId":1},
			 {"guid":"missingFirst","indexerId":1,"mappedMovieId":8},
			 {"guid":"missingLast","indexerId":1,"mappedMovieId":null},
			 {"guid":"shared","indexerId":1,"mappedMovieId":7},
			 {"guid":"unmatched","indexerId":1},
			 {"guid":"shared","indexerId":2,"mappedMovieId":7}]
			"""
		let api = try client(Spy(Data(raw.utf8)))
		let rows = try await api.releases(.rss)
		#expect(rows.map(\.indexerId) == [2, 1])
		#expect(rows.map(\.mappedMovieId) == [7, nil])
		#expect(rows.first?.canTarget(7) == true)
		#expect(rows.last?.canTarget(8) == true)
	}

	@Test(arguments: [
		#""approved":false"#, #""approved":true,"rejected":true"#, #""approved":true,"temporarilyRejected":true"#,
		#""approved":true,"rejections":["Below cutoff"]"#, #""approved":true,"downloadAllowed":false"#,
	])
	func conflictingReviewDecisionsExcludeOnlyTheAffectedKeysInEitherOrder(_ decision: String) async throws {
		let raw = """
			[{"guid":"first","indexerId":1,"mappedMovieId":7,"approved":true},
			 {"guid":"last","indexerId":1,"mappedMovieId":7,\(decision)},
			 {"guid":"first","indexerId":2,"mappedMovieId":7,"approved":true},
			 {"guid":"first","indexerId":1,"mappedMovieId":7,\(decision)},
			 {"guid":"valid","indexerId":1,"mappedMovieId":7,"rejected":true},
			 {"guid":"last","indexerId":1,"mappedMovieId":7,"approved":true}]
			"""
		let rows = try await client(Spy(Data(raw.utf8))).releases(.movie(7))
		#expect(rows.map(\.indexerId) == [2, 1])
		#expect(rows.first?.approved == true)
		#expect(rows.last?.rejected == true)
	}

	@Test(arguments: [
		(#""title":"Orbit""#, #""title":"Harbor""#),
		(#""title":"Orbit""#, #""title":null"#),
		(#""indexer":"North""#, #""indexer":"South""#),
		(#""quality":{"quality":{"id":4}}"#, #""quality":{"quality":{"id":5}}"#),
		(#""quality":{"revision":{"version":1}}"#, #""quality":{"revision":{"version":2}}"#),
		(#""languages":[{"id":1}]"#, #""languages":[{"id":2}]"#),
		(#""languages":[{"name":"English"}]"#, #""languages":[]"#),
		(#""customFormats":[{"name":"Stereo"}]"#, #""customFormats":[{"name":"Mono"}]"#),
		(#""size":100"#, #""size":200"#),
	])
	func conflictingReviewMetadataExcludesBothOrders(_ original: String, _ changed: String) async throws {
		let raw = """
			[{"guid":"first","indexerId":1,\(original)}, {"guid":"last","indexerId":1,\(changed)},
			 {"guid":"first","indexerId":2,\(original)}, {"guid":"first","indexerId":1,\(changed)},
			 {"guid":"last","indexerId":1,\(original)}, {"guid":"first","indexerId":2,\(original)}]
			"""
		let rows = try await client(Spy(Data(raw.utf8))).releases(.rss)
		#expect(rows.map(\.indexerId) == [2])
	}

	@Test(arguments: [true, false])
	func malformedDuplicateFailsTheSearch(_ malformedFirst: Bool) async throws {
		let malformed = #"{"guid":"opaque+1","indexerId":3,"languages":"English"}"#
		let raw = malformedFirst ? "[\(malformed),\(report)]" : "[\(report),\(malformed)]"
		let api = try client(Spy(Data(raw.utf8)))
		await #expect(throws: RadarrError.invalidResponse) { try await api.releases(.movie(7)) }
	}

	@Test func correctionIncludesOriginalQualityAndLanguagesButNoReportMetadata() async throws {
		let row = try JSONDecoder().decode(ReleaseResult.self, from: Data(report.utf8))
		let spy = Spy { request in
			let url = try #require(request.url)
			let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
			return (try #require(request.httpBody), response)
		}
		let api = try client(spy)
		try await api.grab(row, movieID: 8)
		let request = try #require(await spy.requests.first)
		#expect(request.httpMethod == "POST")
		#expect(request.url?.path.hasSuffix("/api/v3/release") == true)
		#expect(request.url?.query == nil)
		let body = try #require(request.httpBody)
		let fields = try #require(JSONSerialization.jsonObject(with: body) as? NSDictionary)
		let source = try #require(JSONSerialization.jsonObject(with: Data(report.utf8)) as? NSDictionary)
		#expect(fields.count == 6)
		#expect(fields["guid"] as? String == "opaque+1")
		#expect(fields["indexerId"] as? Int == 3)
		#expect(fields["movieId"] as? Int == 8)
		#expect(fields["shouldOverride"] as? Bool == true)
		#expect(fields["quality"] as? NSDictionary == source["quality"] as? NSDictionary)
		#expect(fields["languages"] as? NSArray == source["languages"] as? NSArray)
		try await api.grab(row, movieID: 7)
		let ordinary = try #require(await spy.requests.last?.httpBody)
		let keys = try #require(JSONSerialization.jsonObject(with: ordinary) as? [String: Any])
		#expect(Set(keys.keys) == ["guid", "indexerId", "movieId"])
	}

	@Test func invalidCorrectionNeverDispatchesAndWrongEchoIsUncertain() async throws {
		let json = #"{"guid":"sample","indexerId":3,"mappedMovieId":7}"#
		let row = try JSONDecoder().decode(ReleaseResult.self, from: Data(json.utf8))
		for status in [200, 202] {
			let echo = status == 200 ? #"{"guid":"sample","indexerId":4,"movieId":7}"# : json
			let spy = Spy(Data(echo.utf8), status: status)
			let api = try client(spy)
			for invalid in [0, Int.max, 8] {
				await #expect(throws: RadarrError.validation) { try await api.grab(row, movieID: invalid) }
			}
			await #expect(throws: RadarrWriteError.uncertain) { try await api.grab(row, movieID: 7) }
			#expect(await spy.requests.count == 1)
		}
	}
}
