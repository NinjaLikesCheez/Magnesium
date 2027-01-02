extension TautulliClient {
	/// A missing match means the original session is no longer available.
	public func streamData(for stream: LiveStream) async throws -> StreamData? {
		try Task.checkCancellation()
		let data: StreamData
		do {
			data = try await request("get_stream_data", parameters: ["session_key": stream.id])
		} catch is CancellationError {
			throw CancellationError()
		} catch {
			try Task.checkCancellation()
			let current: Activity = try await request("get_activity")
			try Task.checkCancellation()
			guard stream.matches(current) else { return nil }
			throw error
		}
		try Task.checkCancellation()
		let current: Activity = try await request("get_activity")
		try Task.checkCancellation()
		return stream.verified(data, in: current)
	}
}

extension LiveStream {
	fileprivate func matches(_ activity: Activity) -> Bool {
		activity.sessions.contains {
			$0.id == id && (sessionID == nil || $0.sessionID == sessionID)
				&& (ratingKey == nil || $0.ratingKey == ratingKey)
		}
	}

	func verified(_ data: StreamData, in activity: Activity) -> StreamData? {
		guard matches(activity), let current = activity.sessions.first(where: { $0.id == id }),
			data.sessionID == nil || current.sessionID == nil || data.sessionID == current.sessionID,
			viewerID == nil || current.viewerID == viewerID, machineID == nil || current.machineID == machineID,
			data.sessionKey == nil || data.sessionKey == id,
			data.sessionID == nil || sessionID == nil || data.sessionID == sessionID,
			data.ratingKey == nil || ratingKey == nil || data.ratingKey == ratingKey
		else { return nil }
		return data
	}
}

public struct StreamData: Decodable, Sendable {
	public struct Comparison: Identifiable, Sendable {
		public let id: String
		public let source: String?
		public let playback: String?

		public var changed: Bool {
			guard let source, let playback else { return false }
			return source.lowercased() != playback.lowercased()
		}
	}

	let sessionKey: String?
	let sessionID: String?
	let ratingKey: String?
	public let decision: String?
	public let videoDecision: String?
	public let audioDecision: String?
	public let subtitleDecision: String?
	public let hardwareDecode: String?
	public let hardwareEncode: String?
	public let playbackBitrate: Int?
	public let comparisons: [Comparison]

	public init(from decoder: Decoder) throws {
		self.init(try StreamFields(decoder))
	}

	init(_ fields: StreamFields) {
		sessionKey = fields["session_key"]
		sessionID = fields["session_id"]
		ratingKey = fields["rating_key"]
		decision = Self.label(fields["transcode_decision"])
		videoDecision = Self.label(fields["stream_video_decision"] ?? fields["video_decision"])
		audioDecision = Self.label(fields["stream_audio_decision"] ?? fields["audio_decision"])
		subtitleDecision = Self.label(fields["stream_subtitle_decision"] ?? fields["subtitle_decision"])
		hardwareDecode = Self.hardware(fields, "decode")
		hardwareEncode = Self.hardware(fields, "encode")
		playbackBitrate = fields.integer("stream_bitrate")
		let keys = [
			("Container", "container"), ("Bitrate (kbps)", "bitrate"), ("Resolution", "video_resolution"),
			("Dynamic range", "video_dynamic_range"), ("Video", "video_codec"), ("Audio", "audio_codec"),
			("Audio channels", "audio_channels"), ("Subtitles", "subtitle_codec"), ("Language", "subtitle_language"),
		]
		comparisons = keys.compactMap { name, key in
			let source = fields[key]
			let playback = fields["stream_" + key]
			guard source != nil || playback != nil else { return nil }
			return Comparison(id: name, source: source, playback: playback)
		}
	}

	public func merging(_ update: Self?) -> Self {
		guard let update else { return self }
		return Self(base: self, update: update)
	}

	private init(base: Self, update: Self) {
		sessionKey = base.sessionKey
		sessionID = base.sessionID
		ratingKey = base.ratingKey
		decision = update.decision ?? base.decision
		videoDecision = update.videoDecision ?? base.videoDecision
		audioDecision = update.audioDecision ?? base.audioDecision
		subtitleDecision = update.subtitleDecision ?? base.subtitleDecision
		hardwareDecode = update.hardwareDecode ?? base.hardwareDecode
		hardwareEncode = update.hardwareEncode ?? base.hardwareEncode
		playbackBitrate = update.playbackBitrate ?? base.playbackBitrate
		comparisons =
			base.comparisons.map { old in
				guard let new = update.comparisons.first(where: { $0.id == old.id }) else { return old }
				return Comparison(id: old.id, source: new.source ?? old.source, playback: new.playback ?? old.playback)
			} + update.comparisons.filter { new in !base.comparisons.contains { $0.id == new.id } }
	}

	private static func hardware(_ fields: StreamFields, _ step: String) -> String? {
		let key = "transcode_hw_" + step
		let status = step == "decode" ? "transcode_hw_decoding" : "transcode_hw_encoding"
		let flag = fields.flag(status) ?? fields.flag(key)
		if flag == false { return "No" }
		return fields[key + "_title"] ?? (flag == true ? "Yes" : fields[key])
	}

	private static func label(_ value: String?) -> String? {
		switch value?.lowercased() {
		case "direct play", "directplay": "Direct Play"
		case "copy", "direct stream": "Remux (copy)"
		case "transcode": "Transcode"
		case "burn", "burn-in": "Burn-in"
		case "none": "None"
		case nil: nil
		default: "Unknown"
		}
	}
}
