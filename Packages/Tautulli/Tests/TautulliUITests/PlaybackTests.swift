import Foundation
import TautulliAPI
import Testing

@testable import TautulliUI

@MainActor @Suite struct PlaybackTests {
	private func page(_ body: String) throws -> HistoryPage {
		try JSONDecoder().decode(HistoryPage.self, from: Data(body.utf8))
	}

	@Test func duplicateWindowDoesNotHideOlderHistory() async throws {
		let model = HistoryView.Model(query: HistoryQuery())
		let repeated = try page(#"{"recordsFiltered":5,"data":[{"row_id":3},{"row_id":2}]}"#)
		await model.load(model.requestID) { _, _ in repeated }
		model.next()
		await model.load(model.requestID) { _, _ in repeated }
		#expect(model.hasMore)
		model.next()
		await model.load(model.requestID) { _, offset in
			#expect(offset == 4)
			return try page(#"{"recordsFiltered":5,"data":[{"row_id":1}]}"#)
		}
		#expect(model.rows.map(\.id) == [3, 2, 1])
	}

	@Test func overlappingPagesAndLateSearch() async throws {
		let model = HistoryView.Model(query: HistoryQuery())
		let first = try page(#"{"recordsFiltered":4,"data":[{"row_id":1},{"row_id":2}]}"#)
		let second = try page(#"{"recordsFiltered":4,"data":[{"row_id":2},{"row_id":3}]}"#)
		await model.load(model.requestID) { _, _ in first }
		#expect(model.hasMore)
		model.next()
		await model.load(model.requestID) { _, start in
			#expect(start == 2)
			return second
		}
		#expect(model.rows.map(\.id) == [1, 2, 3])
		#expect(model.offset == 4)
		#expect(model.hasMore)
		model.next()
		await model.load(model.requestID) { _, start in
			#expect(start == 4)
			return try page(#"{"recordsFiltered":4,"data":[{"row_id":4}]}"#)
		}
		#expect(model.rows.map(\.id) == [1, 2, 3, 4])
		#expect(!model.hasMore)
		model.query.grouped = true
		await model.load(model.requestID) { query, start in
			#expect(query.grouped && start == 0)
			model.query.media = "movie"
			return first
		}
		#expect(model.rows.isEmpty)
		#expect(model.loading)
	}

	@Test func comparisonUsesDisplayedRefresh() throws {
		let original = try #require(Activity.demo.sessions.first)
		let update = try JSONDecoder().decode(
			StreamData.self, from: Data(#"{"transcode_decision":"transcode","stream_bitrate":640}"#.utf8))
		let snapshot = original.refreshed(with: update)
		let play = try #require(page(#"{"data":[{"row_id":9}]}"#).rows.first)
		#expect(snapshot.details.comparisons.contains { $0.id == "Video" })
		#expect(snapshot.decision == "Transcode")
		#expect(
			PlayDetail.summary(stream: snapshot, play: play, details: play.details)
				.hasPrefix("Snapshot: LAN, Transcode, 640 kbps"))
	}

	@Test func partialDetailsKeepRecordedAudioAndBitrate() throws {
		let history = try page(
			#"{"data":[{"row_id":9,"stream_audio_decision":"copy","stream_bitrate":820}]}"#)
		let play = try #require(history.rows.first)
		let update = try JSONDecoder().decode(StreamData.self, from: Data(#"{"stream_video_decision":"burn"}"#.utf8))
		let stream = try #require(Activity.demo.sessions.first)
		let text = PlayDetail.summary(stream: stream, play: play, details: update)
		#expect(text.contains("820 kbps, video: Burn-in, audio: Remux (copy)"))
	}

	@Test func anonymousPreviewUsesOnlyKnownLabelsAndNumbers() throws {
		let stream = try #require(Activity.demo.sessions.first)
		let result = try page(
			"""
			{"data":[{"row_id":78,"player":"private","location":"private","user":"private","title":"private",
			"transcode_decision":"transcode","stream_audio_decision":"private","stream_bitrate":"1200"}]}
			""")
		let play = try #require(result.rows.first)
		let summary = PlayDetail.summary(stream: stream, play: play, details: play.details)
		#expect(!summary.contains("private"))
		#expect(!summary.contains(stream.title))
		#expect(!summary.contains(stream.viewer))
		#expect(summary.contains("Direct Play"))
		#expect(summary.contains("Transcode"))
		#expect(summary.contains("1200 kbps"))
	}

	@Test func refreshCoalescesAndStopsOnCancellation() async throws {
		let feed = ActivityFeed()
		let (events, signal) = AsyncStream<Int>.makeStream()
		var calls = 0
		let task = Task {
			await feed.poll {
				calls += 1
				signal.yield(calls)
				feed.wake()
				if calls == 2 { throw TautulliError.plexOffline }
				return .demo
			}
		}
		defer { task.cancel() }
		var iterator = events.makeAsyncIterator()
		_ = await iterator.next()
		#expect(feed.value != nil)
		feed.wake()
		feed.wake()
		_ = await iterator.next()
		#expect(feed.stale)
		#expect(feed.problem == .api(.plexOffline))
		feed.wake()
		_ = await iterator.next()
		#expect(!feed.stale)
		#expect(feed.problem == nil)
		task.cancel()
		await task.value
		feed.wake()
		#expect(calls == 3)
	}
}
