import Foundation
import Observation
import RadarrAPI
import SwiftUI

/// A live refresh replaces the loaded prefix in one GET; normal paging keeps its original stride.
func visiblePages(count: Int?, pageSize: Int) -> Int {
	guard let count, count > 0, pageSize > 0 else { return 1 }
	return (count - 1) / pageSize + 1
}

/// One feed per connection generation. Visible destinations own the readers, not the cached installation.
@MainActor final class RadarrUpdates {
	typealias Sleep = @MainActor @Sendable (Duration) async throws -> Void
	enum Surface {
		case formats
		case movies, calendar, collections, queue, commands, history, tags, qualitySizes

		func affected(by events: Set<RadarrEvent>) -> Bool {
			if events.contains(.connected) { return true }
			switch self {
			case .movies: return events.contains(.movie)
			case .qualitySizes: return events.contains(.qualityDefinition)
			case .formats: return events.contains(.formatPolicy)
			case .tags: return !events.isDisjoint(with: [.tag, .movie])
			case .calendar: return !events.isDisjoint(with: [.movie, .calendar])
			case .collections: return !events.isDisjoint(with: [.movie, .collection])
			case .queue: return events.contains(.queue)
			case .commands: return events.contains(.command)
			case .history: return !events.isDisjoint(with: [.history, .queue])
			}
		}
	}

	@MainActor private final class Reader {
		let surface: Surface
		let signal = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
		var dirty = false

		init(_ surface: Surface) { self.surface = surface }

		func invalidate() {
			guard !dirty else { return }
			dirty = true
			signal.continuation.yield(())
		}

		func ready(unless busy: @MainActor () -> Bool) -> Bool {
			guard dirty else { return false }
			if busy() {
				// Track only while blocked. One change wakes the same reader to recheck all gates.
				let wake = signal.continuation
				withObservationTracking { _ = busy() } onChange: { wake.yield(()) }
				return false
			}
			dirty = false
			return true
		}
	}

	private weak var session: RadarrSession?
	private let sleep: Sleep
	private var readers: [UUID: Reader] = [:]
	private var feed: Task<Void, Never>?
	private var stopping: Task<Void, Never>?
	private var batch: Task<Void, Never>?
	private var pending: Set<RadarrEvent> = []
	private var epoch = UUID()
	var count: Int { readers.count }

	init(session: RadarrSession, sleep: @escaping Sleep) {
		self.session = session
		self.sleep = sleep
	}

	func watch(
		_ surface: Surface, busy: @MainActor () -> Bool = { false }, refresh: @MainActor () async -> Void
	) async {
		guard session?.isConfigured == true, !Task.isCancelled else { return }
		let id = UUID()
		// A slow read can accumulate only one trailing refresh. Never cancel it for the next event.
		let reader = Reader(surface)
		readers[id] = reader
		if feed == nil {
			feed = Task { [epoch, stopping] in
				await stopping?.value
				await run(epoch)
			}
		}
		defer { remove(id) }
		await withTaskCancellationHandler {
			for await _ in reader.signal.stream {
				guard !Task.isCancelled, session != nil else { return }
				if reader.ready(unless: busy) { await refresh() }
			}
		} onCancel: {
			Task { @MainActor in self.remove(id) }
		}
	}

	private func remove(_ id: UUID) {
		guard let reader = readers.removeValue(forKey: id) else { return }
		reader.signal.continuation.finish()
		if readers.isEmpty { stop() }
	}

	func invalidate() {
		session = nil
		stop()
		for reader in readers.values { reader.signal.continuation.finish() }
		readers.removeAll()
	}

	private func stop() {
		epoch = UUID()
		feed?.cancel()
		stopping = feed
		feed = nil
		batch?.cancel()
		batch = nil
		pending.removeAll()
	}

	private func run(_ token: UUID) async {
		while token == epoch, !Task.isCancelled, let session {
			do {
				// The child ends with this listen attempt, before the faster reconnect poll starts.
				async let _: Void = reconcile(token)
				try await session.withClient { [self] client in
					try await client.observeEvents { event in await self.enqueue(event, token: token) }
				}
			} catch {
				// A missing hub, refused upgrade or close is recoverable. Never expose the transport error.
			}
			guard token == epoch, !Task.isCancelled else { return }
			do { try await sleep(.seconds(30)) } catch { return }
			guard token == epoch, !Task.isCancelled else { return }
			resync()
		}
	}

	// A successful handshake and regular pings don't prove the server speaks our event dialect.
	private func reconcile(_ token: UUID) async {
		while token == epoch, !Task.isCancelled {
			do { try await sleep(.seconds(120)) } catch { return }
			guard token == epoch, !Task.isCancelled else { return }
			resync()
		}
	}

	private func resync() {
		session?.recordActivity(.connected)
		publish([.connected])
	}

	private func enqueue(_ event: RadarrEvent, token: UUID) {
		guard token == epoch, !Task.isCancelled else { return }
		// In-flight checks lose authority immediately, even when their reader is blocked.
		session?.recordActivity(event)
		pending.insert(event)
		guard batch == nil else { return }
		batch = Task {
			do { try await sleep(.seconds(1)) } catch { return }
			guard token == epoch, !Task.isCancelled else { return }
			publish(pending)
			pending.removeAll()
			batch = nil
		}
	}

	private func publish(_ events: Set<RadarrEvent>) {
		for reader in readers.values where reader.surface.affected(by: events) { reader.invalidate() }
	}
}

private struct UpdateObservation: ViewModifier {
	@Environment(\.scenePhase) private var phase
	let updates: RadarrUpdates
	let surface: RadarrUpdates.Surface
	let busy: @MainActor () -> Bool
	let refresh: @MainActor () async -> Void

	func body(content: Content) -> some View {
		let active = phase == .active ? ObjectIdentifier(updates) : nil
		content.task(id: active) {
			if active != nil { await updates.watch(surface, busy: busy, refresh: refresh) }
		}
	}
}

extension View {
	@MainActor func radarrUpdates(
		_ session: RadarrSession, _ surface: RadarrUpdates.Surface, busy: @escaping @MainActor () -> Bool = { false },
		refresh: @escaping @MainActor () async -> Void
	) -> some View {
		modifier(UpdateObservation(updates: session.updates, surface: surface, busy: busy, refresh: refresh))
	}
}
