import Foundation

public struct LiveHints: OptionSet, Sendable {
	public let rawValue: Int
	public init(rawValue: Int) { self.rawValue = rawValue }
	public static let library = Self(rawValue: 1)
	public static let activity = Self(rawValue: 2)
	public static let commands = Self(rawValue: 4)
	public static let health = Self(rawValue: 8)
	public static let all: Self = [.library, .activity, .commands, .health]
	public static func parse(_ text: String) throws -> Self {
		var hints = Self()
		for chunk in text.split(separator: "\u{1e}") {
			let value = try JSONDecoder().decode(Wire.self, from: Data(chunk.utf8))
			if value["error"] != .null || value["type"].integer == 7 { throw Failure.offline }
			if value == .map([:]) { hints.formUnion(.all) }
			guard value["target"].string.lowercased() == "receivemessage" else { continue }
			for arg in value["arguments"].items {
				switch arg["name"].string.lowercased() {
				case "series", "episode", "episodefile", "episodefiledeleted", "episodefileadded": hints.insert(.library)
				case "queue", "queuedetails", "queueitem", "history", "grabbed", "download": hints.insert(.activity)
				case "command": hints.insert(.commands)
				case "health": hints.insert(.health)
				case "sync", "fullsync": hints.insert(.all)
				default: break
				}
			}
		}
		return hints
	}
}
private actor Collected {
	var hints = LiveHints()
	func add(_ value: LiveHints) { hints.formUnion(value) }
	func drain() -> LiveHints { defer { hints = [] }; return hints }
}
extension Client {
	public func subscribe(_ receive: @escaping @MainActor @Sendable (LiveHints) async -> Void) async throws {
		let socket = try await liveSocket()
		let batch = Collected()
		socket.resume()
		defer { socket.cancel(with: .goingAway, reason: nil) }
		try await withTaskCancellationHandler {
			try await socket.send(.string("{\"protocol\":\"json\",\"version\":1}\u{1e}"))
			try await withThrowingTaskGroup(of: Void.self) { group in
				group.addTask {
					while !Task.isCancelled {
						let frame = try await socket.receive()
						guard case .string(let text) = frame else { throw Failure.invalidResponse }
						await batch.add(try LiveHints.parse(text))
					}
				}
				group.addTask {
					var count = 0
					while !Task.isCancelled {
						try await Task.sleep(for: .seconds(2))
						let hints = await batch.drain()
						if !hints.isEmpty { await receive(hints) }
						count += 1
						if count % 5 == 0 { try await socket.send(.string("{\"type\":6}\u{1e}")) }
					}
				}
				defer { socket.cancel(); group.cancelAll() }
				_ = try await group.next()
			}
		} onCancel: {
			socket.cancel()
		}
	}
}
