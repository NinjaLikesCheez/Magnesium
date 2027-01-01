import Foundation
import Observation
import TautulliAPI

/// One feed per connection generation. SwiftUI owns the task, including its network requests.
@MainActor @Observable
final class ActivityFeed {
	let monitor = ForegroundMonitor()
	private(set) var value: Activity?
	private(set) var problem: Problem?
	private(set) var loading = false
	private(set) var stale = false
	private var sleeper: Task<Void, Never>?
	private var owner: UUID?

	func wake() { sleeper?.cancel() }

	func poll(_ fetch: @MainActor () async throws -> Activity) async {
		let token = UUID()
		owner = token
		wake()
		defer {
			if owner == token {
				stale = value != nil
				monitor.clearSnapshot()
				owner = nil
			}
		}
		while !Task.isCancelled && owner == token {
			if loading {
				try? await Task.sleep(for: .milliseconds(100))
				continue
			}
			loading = true
			let result: Result<Activity, any Error>
			do { result = .success(try await fetch()) } catch { result = .failure(error) }
			loading = false
			guard !Task.isCancelled, owner == token else { return }
			switch result {
			case .success(let activity):
				monitor.record(activity, at: Date())
				value = activity
				problem = nil
				stale = false
			case .failure(let error):
				monitor.record(nil, at: Date())
				problem = Problem(error)
				stale = value != nil
			}
			let delay = problem == nil && value?.sessions.isEmpty == false ? 5 : 30
			let timer = Task<Void, Never> { try? await Task.sleep(for: .seconds(delay)) }
			sleeper = timer
			await withTaskCancellationHandler {
				await timer.value
			} onCancel: {
				timer.cancel()
			}
			if owner == token { sleeper = nil }
		}
	}
}
