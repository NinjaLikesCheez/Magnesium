import Foundation
import Testing

@testable import TautulliAPI

@Suite struct ActivityTests {
	private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
		try JSONDecoder().decode(type, from: Data(json.utf8))
	}

	@Test func mixedActivity() throws {
		let activity = try decode(
			Activity.self,
			"""
			{"total_bandwidth":"830","sessions":[
			 {"session_key":4,"state":"playing","location":"lan","bandwidth":830,"progress_percent":"35.5"},
			 {"session_key":"5","state":"paused","view_offset":150,"duration":"100"},
			 {"session_key":6,"state":"buffering","duration":0,"live":true}]}
			""")
		#expect(activity.sessions.map(\.id) == ["4", "5", "6"])
		#expect(activity.sessions.map(\.progress) == [0.355, 1, nil])
		#expect(activity.sessions.first?.location == "LAN")
		#expect(activity.sessions.first?.bandwidth == 830)
		#expect(activity.bandwidth == 830)
		#expect(activity.sessions.last?.isLive == true)
	}

	@Test func audioOnlyConversion() throws {
		let result = try decode(
			StreamData.self,
			"""
			{"stream_video_decision":"copy","stream_audio_decision":"transcode",
			 "audio_channels":6,"stream_audio_channels":"2","video_codec":"hevc","stream_video_codec":"HEVC"}
			""")
		#expect(result.videoDecision == "Remux (copy)")
		#expect(result.audioDecision == "Transcode")
		#expect(result.comparisons.filter(\.changed).map(\.id) == ["Audio channels"])
	}

	@Test func burnInAndUnknown() throws {
		let data = try decode(
			StreamData.self,
			"""
			{"stream_subtitle_decision":"burn","transcode_decision":"future","transcode_hw_decode":1}
			""")
		#expect(data.subtitleDecision == "Burn-in")
		#expect(data.decision == "Unknown")
		#expect(data.hardwareDecode == "Yes")
		#expect(data.hardwareEncode == nil)
	}

	@Test func hardwareTitles() throws {
		let data = try decode(
			StreamData.self,
			#"{"transcode_hw_decoding":1,"transcode_hw_decode_title":"VideoToolbox","transcode_hw_encoding":0}"#)
		#expect(data.hardwareDecode == "VideoToolbox")
		#expect(data.hardwareEncode == "No")
	}

	@Test func endingOrReplacedSession() throws {
		let stream = try #require(Activity.demo.sessions.first)
		let idle = try decode(Activity.self, #"{"sessions":[]}"#)
		let replaced = try decode(Activity.self, #"{"sessions":[{"session_key":1,"rating_key":999}]}"#)
		#expect(stream.verified(stream.details, in: idle) == nil)
		#expect(stream.verified(stream.details, in: replaced) == nil)
		#expect(stream.verified(stream.details, in: .demo) != nil)
	}

	@Test func conflictingSessionEvidence() throws {
		let original = try #require(Activity.demo.sessions.first)
		let details = try decode(StreamData.self, #"{"session_id":"old"}"#)
		let now = try decode(Activity.self, #"{"sessions":[{"session_key":1,"rating_key":101,"session_id":"new"}]}"#)
		#expect(original.verified(details, in: now) == nil)
	}

	@Test func rejectsMissingIdentity() {
		#expect(throws: TautulliError.malformed) {
			try decode(Activity.self, #"{"sessions":[{"session_key":""}]}"#)
		}
	}
}
