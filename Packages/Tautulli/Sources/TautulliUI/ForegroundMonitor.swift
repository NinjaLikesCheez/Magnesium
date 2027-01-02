import AppIntents
import SwiftUI
import TautulliAPI

@MainActor @Observable final class ForegroundMonitor {
	enum Kind: String, Hashable {
		case offline = "Activity unavailable"
		case playing = "Playback started"
		case buffering = "Buffering detected"
		case recovered = "Activity available again"
	}

	struct Event: Identifiable {
		let id = UUID()
		let date: Date
		let kind: Kind
	}

	var enabled = false {
		didSet {
			if !enabled { events = []; previous = [] }
		}
	}
	var quiet = false
	private(set) var events: [Event] = []
	private var previous: Set<Kind> = []
	private var total: Int?
	private(set) var updated: Date?
	private(set) var pinned: LiveStream?

	func pin(_ stream: LiveStream?) { pinned = stream }

	// A periodic timeline's scheduled date can predate the most recent response.
	var freshUpdate: Date? { count(at: .now) == nil ? nil : updated }

	func count(at date: Date) -> Int? {
		guard let updated, (0..<60).contains(date.timeIntervalSince(updated)) else { return nil }
		return total
	}

	func clearSnapshot() {
		total = nil
		updated = nil
		pinned = nil
	}

	func record(_ activity: Activity?, at date: Date, hour: Int? = nil) {
		total = activity?.sessions.count
		updated = activity == nil ? nil : date
		if let pinned {
			self.pinned = activity?.sessions.first { pinned.sameSession(as: $0) }
		}
		guard enabled else { return }
		var states: Set<Kind> = []
		if let activity {
			if activity.sessions.contains(where: { $0.state == "playing" }) { states.insert(.playing) }
			if activity.sessions.contains(where: { $0.state == "buffering" }) { states.insert(.buffering) }
			if previous.contains(.offline) { states.insert(.recovered) }
		} else {
			states.insert(.offline)
		}
		defer { previous = states }
		let localHour = hour ?? Calendar.current.component(.hour, from: date)
		guard !quiet || (7..<22).contains(localHour) else { return }
		for kind in states.subtracting(previous).sorted(by: { $0.rawValue < $1.rawValue }) {
			events.insert(Event(date: date, kind: kind), at: 0)
		}
		events = Array(events.prefix(30))
	}
}

@MainActor @Observable final class ShortcutSelection {
	static let shared = ShortcutSelection()
	weak var monitor: ForegroundMonitor?
}

public struct TautulliShortcuts: AppIntentsPackage {}

public struct PlaybackCountIntent: AppIntent {
	public static let title: LocalizedStringResource = "Read Selected Tautulli Stream Count"
	public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
	public init() {}

	@MainActor public func perform() async throws -> some IntentResult & ReturnsValue<String> {
		guard let monitor = ShortcutSelection.shared.monitor, let count = monitor.count(at: Date()),
			let updated = monitor.updated
		else {
			return .result(value: "Select a server in Magnesium and refresh activity.")
		}
		return .result(value: "\(count) streams at \(updated.formatted(date: .omitted, time: .standard))")
	}
}
