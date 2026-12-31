import Foundation

package struct AdminTask: Decodable, Identifiable, Sendable, Equatable {
	package enum Maintenance: String, Sendable {
		case health = "CheckHealth"
		case cache = "ClearExpiredCache"
		case housekeeping = "Housekeeping"
	}

	package let id: Int
	package let taskName, name: String?
	package let interval: Int?
	package let lastExecution, lastStartTime, nextExecution: String?
	private let lastDuration: String?

	package var maintenance: Maintenance? { taskName.flatMap(Maintenance.init(rawValue:)) }

	// A running job or a clock adjustment can produce a negative TimeSpan.
	package var duration: String? {
		guard let lastDuration, !lastDuration.isEmpty, !lastDuration.hasPrefix("-"),
			lastDuration.allSatisfy({ $0.isNumber || $0 == ":" || $0 == "." }) else { return nil }
		return lastDuration
	}
}

package struct ServerOperationCommand: Decodable, Identifiable, Sendable {
	package let id: Int
	package let name: String
	package let status: RadarrCommand.Status
	private let result: String?

	package var active: Bool { status == .started || status == .queued }
	package var succeeded: Bool { status == .completed && result != "unsuccessful" }
}

package enum ServerOperationAction: Sendable, Equatable {
	case maintenance(Int, AdminTask.Maintenance)
	case clearEvents, restart, shutdown
	case install(String)

	package var command: String? {
		switch self {
		case .maintenance(_, let job): job.rawValue
		case .clearEvents: "ClearLog"
		case .install: "ApplicationUpdate"
		case .restart, .shutdown: nil
		}
	}
}

extension RadarrClient {
	package func scheduledTasks() async throws -> [AdminTask] {
		let tasks: [AdminTask] = try await get("system/task")
		guard tasks.allSatisfy({ validID($0.id) }), Set(tasks.map(\.id)).count == tasks.count else {
			throw RadarrError.invalidResponse
		}
		return tasks
	}

	package func activeOperations() async throws -> [ServerOperationCommand] {
		let commands: [ServerOperationCommand] = try await get("command")
		let active = commands.filter(\.active)
		guard Set(active.map(\.id)).count == active.count, active.allSatisfy({ validID($0.id) }) else {
			throw RadarrError.invalidResponse
		}
		return active
	}

	package func operationStatus(_ previous: ServerOperationCommand) async throws -> ServerOperationCommand {
		guard validID(previous.id) else { throw RadarrError.validation }
		let current: ServerOperationCommand = try await get("command/\(previous.id)")
		guard current.id == previous.id, current.name == previous.name else { throw RadarrError.invalidResponse }
		return current
	}

	package func startOperation(_ action: ServerOperationAction) async throws -> ServerOperationCommand? {
		guard let name = action.command else {
			let restart = action == .restart
			let reply: [String: Bool] = try await post(
				restart ? "system/restart" : "system/shutdown", body: [String: String](), expectedStatus: 200)
			guard reply == [restart ? "restarting" : "shuttingDown": true] else { throw RadarrWriteError.uncertain }
			return nil
		}
		do {
			let job: ServerOperationCommand = try await post("command", body: ["name": name], expectedStatus: 201)
			guard job.name == name, validID(job.id) else { throw RadarrWriteError.uncertain }
			return job
		} catch RadarrError.http(404) {
			// The controller can enqueue before it tries to resolve the created command.
			throw RadarrWriteError.uncertain
		}
	}
}
