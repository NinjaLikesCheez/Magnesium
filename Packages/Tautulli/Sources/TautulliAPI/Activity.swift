import Foundation

extension TautulliClient {
	public func activity() async throws -> Activity {
		try Task.checkCancellation()
		let status: PlexStatus?
		do {
			status = try await request("server_status")
		} catch is CancellationError {
			throw CancellationError()
		} catch {
			// Older servers may not expose server_status. get_activity is authoritative then.
			status = nil
		}
		try Task.checkCancellation()
		if status?.connected == false { throw TautulliError.plexOffline }
		let activity: Activity = try await request("get_activity")
		try Task.checkCancellation()
		return activity
	}
}

private struct PlexStatus: Decodable, Sendable {
	let connected: Bool?

	init(from decoder: Decoder) throws {
		connected = try StreamFields(decoder).flag("connected")
	}
}

public struct Activity: Decodable, Sendable {
	public let sessions: [LiveStream]
	public let bandwidth: Int?

	public init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		sessions = try decoder.container(keyedBy: StreamKey.self).decode([LiveStream].self, forKey: StreamKey("sessions"))
		guard Set(sessions.map(\.id)).count == sessions.count else { throw TautulliError.malformed }
		bandwidth = fields.integer("total_bandwidth")
	}

	private init(demo sessions: [LiveStream]) {
		self.sessions = sessions
		bandwidth = sessions.compactMap(\.bandwidth).reduce(0, +)
	}

	public static var demo: Activity {
		Activity(demo: [
			LiveStream(
				id: "1",
				fields: [
					"media_type": "movie", "title": "The Paper Lighthouse", "friendly_name": "Alex", "player": "TV",
					"state": "playing", "location": "lan", "bandwidth": "12500", "progress_percent": "63",
					"transcode_decision": "direct play", "video_codec": "hevc", "stream_video_codec": "hevc",
					"video_dynamic_range": "HDR10", "stream_video_dynamic_range": "HDR10", "rating_key": "101",
				]),
			LiveStream(
				id: "2",
				fields: [
					"media_type": "episode", "full_title": "Harbor · The Return", "friendly_name": "Sky", "player": "Web",
					"state": "paused", "location": "wan", "bandwidth": "3500", "progress_percent": "24",
					"transcode_decision": "transcode", "stream_video_decision": "copy", "stream_audio_decision": "transcode",
					"audio_codec": "ac3", "stream_audio_codec": "aac", "audio_channels": "6", "stream_audio_channels": "2",
					"rating_key": "102",
				]),
			LiveStream(
				id: "3",
				fields: [
					"media_type": "track", "full_title": "Ember Trio · April", "friendly_name": "Sam", "player": "Phone",
					"state": "playing", "location": "lan", "bandwidth": "320", "progress_percent": "80",
					"transcode_decision": "direct play", "audio_codec": "mp3", "stream_audio_codec": "mp3", "rating_key": "103",
				]),
			LiveStream(
				id: "4",
				fields: [
					"media_type": "episode", "live": "1", "channel_title": "Live TV · Field Report", "friendly_name": "Kai",
					"player": "Tablet", "state": "buffering", "location": "wan", "bandwidth": "4500",
					"transcode_decision": "copy", "container": "mpegts", "stream_container": "mp4",
				]),
		])
	}
}

public struct LiveStream: Decodable, Identifiable, Sendable {
	public let id: String
	public let title: String
	public let viewer: String
	public let player: String
	public let state: String
	public var decision: String { details.decision ?? "Unknown" }
	public let location: String
	public let bandwidth: Int?
	public let progress: Double?
	public let ratingKey: String?
	public let mediaType: String?
	public let isLive: Bool
	public private(set) var details: StreamData
	let sessionID: String?
	let viewerID: String?
	let machineID: String?

	package func sameSession(as other: Self) -> Bool {
		id == other.id && sessionID == other.sessionID && ratingKey == other.ratingKey
			&& viewerID == other.viewerID && machineID == other.machineID && viewer == other.viewer
			&& title == other.title && player == other.player
	}

	public func refreshed(with update: StreamData?) -> Self {
		var snapshot = self
		snapshot.details = details.merging(update)
		return snapshot
	}

	public init(from decoder: Decoder) throws {
		let fields = try StreamFields(decoder)
		guard let key = fields["session_key"] else { throw TautulliError.malformed }
		self.init(id: key, fields: fields)
	}

	fileprivate init(id: String, fields: StreamFields) {
		self.id = id
		sessionID = fields["session_id"]
		viewerID = fields["user_id"]
		machineID = fields["machine_id"]
		ratingKey = fields["rating_key"]
		mediaType = fields["media_type"]
		isLive = fields.flag("live") == true
		title = fields["full_title"] ?? fields["title"] ?? fields["channel_title"] ?? "Unknown title"
		viewer = fields["friendly_name"] ?? fields["user"] ?? fields["username"] ?? "Unknown viewer"
		player = fields["player"] ?? fields["product"] ?? "Unknown player"
		state = fields["state"] ?? "Unknown"
		location = fields["location"]?.uppercased() ?? "Unknown"
		bandwidth = fields.integer("bandwidth")
		details = StreamData(fields)
		if let percent = fields["progress_percent"].flatMap(Double.init), percent.isFinite {
			progress = min(1, max(0, percent / 100))
		} else if let offset = fields.integer("view_offset"), let duration = fields.integer("duration"), duration > 0 {
			progress = min(1, Double(offset) / Double(duration))
		} else {
			progress = nil
		}
	}
}
