import Foundation
import Synchronization

/// Radarr v7.1.2.11103 MessageHub and RestControllerWithSignalR. Never persist or apply pushed resources.
public enum RadarrEvent: Sendable, Hashable {
	case formatPolicy
	case connected, movie, collection, calendar, command, queue, history, tag, qualityDefinition
}

public protocol RadarrEventTransport: Sendable {
	func listen(_ request: URLRequest, receive: @Sendable (RadarrEvent) async -> Void) async throws
}

struct HubDecoder {
	private struct Body: Decodable { let action: String? }
	private struct Message: Decodable {
		let name: String
		let body: Body?
	}
	private struct Envelope: Decodable {
		let type: Int
		let target: String?
		let arguments: [Message]?
	}

	private var pending = Data()
	private var connected = false
	static let limit = 1_048_576

	mutating func append(_ text: String) throws -> Set<RadarrEvent> {
		var events: Set<RadarrEvent> = []
		// Scan each byte once, even if an upgrade proxy splits a record or batches a storm.
		var bytes = text.utf8[...]
		while let end = bytes.firstIndex(of: 0x1e) {
			pending.append(contentsOf: bytes[..<end])
			bytes = bytes[bytes.index(after: end)...]
			guard pending.count <= Self.limit else { throw RadarrError.invalidResponse }
			let data = pending
			pending = Data()
			if !connected {
				guard let reply = try? JSONDecoder().decode([String: String].self, from: data), reply.isEmpty else {
					throw RadarrError.invalidResponse
				}
				connected = true
				events.insert(.connected)
				continue
			}
			guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { continue }
			guard envelope.type != 7 else { throw RadarrError.invalidResponse }
			guard envelope.type == 1, envelope.target == "receiveMessage", envelope.arguments?.count == 1,
				let message = envelope.arguments?.first, let action = message.body?.action,
				["created", "updated", "deleted", "sync"].contains(action) else { continue }
			switch message.name.lowercased() {
			case "movie", "moviefile": events.insert(.movie)
			case "collection": events.insert(.collection)
			case "calendar": events.insert(.calendar)
			case "command": events.insert(.command)
			case "queue", "queue/details", "queue/status": events.insert(.queue)
			case "history": events.insert(.history)
			case "qualitydefinition": events.insert(.qualityDefinition)
			case "customformat", "qualityprofile": events.insert(.formatPolicy)
			case "tag", "autotagging": events.insert(.tag)
			default: continue
			}
		}
		pending.append(contentsOf: bytes)
		guard pending.count <= Self.limit else { throw RadarrError.invalidResponse }
		return events
	}
}

private final class HubDeadline: Sendable {
	private let instant = Mutex(ContinuousClock.now + .seconds(12))

	var isActive: Bool { instant.withLock { $0 > .now } }

	func refresh() {
		instant.withLock { $0 = .now + .seconds(36) }
	}
}

extension SessionTransport: RadarrEventTransport {
	func listen(_ request: URLRequest, receive: @Sendable (RadarrEvent) async -> Void) async throws {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.urlCache = nil
		configuration.httpCookieStorage = nil
		configuration.urlCredentialStorage = nil
		let session = URLSession(configuration: configuration, delegate: RedirectBlocker(), delegateQueue: nil)
		let socket = session.webSocketTask(with: request)
		socket.maximumMessageSize = HubDecoder.limit
		defer { session.invalidateAndCancel() }
		try await withTaskCancellationHandler {
			try Task.checkCancellation()
			socket.resume()
			try await socket.send(.string("{\"protocol\":\"json\",\"version\":1}\u{1e}"))
			try await read(socket, receive: receive)
		} onCancel: {
			socket.cancel()
		}
	}

	private func read(_ socket: URLSessionWebSocketTask, receive: @Sendable (RadarrEvent) async -> Void) async throws {
		let deadline = HubDeadline()
		try await withThrowingTaskGroup(of: Void.self) { group in
			group.addTask {
				defer { socket.cancel() }
				while !Task.isCancelled {
					try await Task.sleep(for: .seconds(12))
					guard deadline.isActive else { throw RadarrError.transport }
					try await socket.send(.string("{\"type\":6}\u{1e}"))
				}
			}
			defer {
				group.cancelAll()
				socket.cancel()
			}
			var decoder = HubDecoder()
			while !Task.isCancelled {
				guard case .string(let text) = try await socket.receive() else { throw RadarrError.invalidResponse }
				let events = try decoder.append(text)
				deadline.refresh()
				for event in events {
					try Task.checkCancellation()
					await receive(event)
				}
			}
		}
	}
}
