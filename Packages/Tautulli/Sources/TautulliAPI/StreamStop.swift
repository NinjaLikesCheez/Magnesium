import Foundation
import Observation

extension LiveStream {
	public var canStop: Bool {
		sessionID != nil && viewerID != nil && machineID != nil && ratingKey != nil
			&& id.utf8.allSatisfy { (48...57).contains($0) }
			&& ["playing", "paused", "buffering"].contains(state.lowercased())
			&& title != "Unknown title" && viewer != "Unknown viewer" && player != "Unknown player"
	}

	fileprivate func stillPlaying(in activity: Activity) -> Bool {
		let matches = activity.sessions.filter { $0.sessionID == sessionID }
		guard matches.count == 1, let live = matches.first else { return false }
		return live.canStop && live.id == id && live.ratingKey == ratingKey && live.viewerID == viewerID
			&& live.machineID == machineID && live.title == title && live.viewer == viewer && live.player == player
	}
}

/// One confirmation authorizes at most one POST, even if its response is lost.
@MainActor @Observable public final class StreamStop {
	public enum Outcome: Equatable { case accepted, ended, notSent, rejected, unknown }
	public private(set) var started = false
	public private(set) var outcome: Outcome?
	public private(set) var stillPlaying: Bool?

	public init() {}

	public func submit(
		_ stream: LiveStream, message: String, client: TautulliClient, authorized: @MainActor () -> Bool
	) async {
		guard !started else { return }
		started = true
		guard stream.canStop, let sessionID = stream.sessionID, !Task.isCancelled, authorized(),
			let current: Activity = try? await client.request("get_activity"), !Task.isCancelled, authorized()
		else {
			outcome = .notSent
			return
		}
		guard stream.stillPlaying(in: current) else {
			outcome = .ended
			return
		}
		var parameters = ["session_key": stream.id, "session_id": sessionID]
		if !message.isEmpty { parameters["message"] = message }
		let result: Outcome
		do {
			let _: Receipt = try await client.request(
				"terminate_session", parameters: parameters, post: true, authorized: authorized)
			result = .accepted
		} catch is TautulliClient.AuthorizationExpired {
			outcome = .notSent
			return
		} catch TautulliError.rejected, TautulliError.http(401), TautulliError.http(403) {
			result = .rejected
		} catch {
			result = .unknown
		}
		if let latest: Activity = try? await client.request("get_activity") {
			if stream.stillPlaying(in: latest) {
				stillPlaying = true
			} else if !latest.sessions.contains(where: { $0.id == stream.id || $0.sessionID == sessionID }) {
				stillPlaying = false
			}
		}
		outcome = result
	}

	private struct Receipt: Decodable, Sendable {
		init(from decoder: Decoder) throws {}
	}
}
