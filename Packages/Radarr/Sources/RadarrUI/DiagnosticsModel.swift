import Foundation
import Observation
import RadarrAPI

extension Diagnostics {
	@MainActor final class Model {
		let session: RadarrSession
		let generation: UUID
		let status: Reading<SystemStatus>
		let health: Reading<[HealthCheck]>
		let storage: Reading<[DiskSpace]>

		init(session: RadarrSession) {
			self.session = session
			generation = session.generation
			status = Reading(session: session) { client in
				let result = try await client.systemStatus()
				guard result.appName == "Radarr" else { throw ConnectionForm.Model.Problem.service }
				guard result.supportedBuild else { throw ConnectionForm.Model.Problem.unsupported }
				return result
			}
			health = Reading(session: session) { try await $0.health() }
			storage = Reading(session: session) { try await $0.diskSpace() }
		}

		func refresh() async {
			async let server: Void = status.refresh()
			async let checks: Void = health.refresh()
			async let disks: Void = storage.refresh()
			_ = await (server, checks, disks)
		}

		// Never interpolate the installation name, paths, labels, messages or arbitrary server strings.
		var summary: String? {
			guard session.generation == generation, session.isConfigured,
				status.value != nil || health.value != nil || storage.value != nil else { return nil }
			let server = status.describe { "Radarr \($0.version.prefix(1)) · \($0.environment)" }
			let checks = health.describe { rows in
				let counts = HealthCheck.Severity.allCases.compactMap { level -> String? in
					let count = rows.count { $0.severity == level }
					return count == 0 ? nil : "\(count) \(level.rawValue)"
				}
				return counts.isEmpty ? "No issues reported" : counts.joined(separator: ", ")
			}
			let disks = storage.describe { rows in
				"\(rows.count) volumes, \(rows.count { !$0.hasCapacity }) unknown"
			}
			return "\(server)\nHealth: \(checks)\nStorage: \(disks)"
		}
	}

	@Observable @MainActor final class Reading<Value: Sendable> {
		private let session: RadarrSession
		private let generation: UUID
		private let read: @Sendable (RadarrClient) async throws -> Value
		private var token: UUID?
		private(set) var value: Value?
		private(set) var problem: ConnectionForm.Model.Problem?
		var loading: Bool { token != nil }
		var request = UUID()

		init(session: RadarrSession, read: @escaping @Sendable (RadarrClient) async throws -> Value) {
			self.session = session
			generation = session.generation
			self.read = read
		}

		func refresh() async {
			guard generation == session.generation, !Task.isCancelled else { return }
			let current = UUID()
			token = current
			defer { if current == token { token = nil } }
			do {
				let result = try await session.withClient(read)
				guard current == token, generation == session.generation, !Task.isCancelled else { return }
				value = result
				problem = nil
			} catch {
				guard current == token, generation == session.generation, !Task.isCancelled else { return }
				problem = error as? ConnectionForm.Model.Problem ?? .init(error)
			}
		}

		func describe(_ render: (Value) -> String) -> String {
			guard let value else { return "unavailable" }
			return problem == nil ? render(value) : "stale · " + render(value)
		}
	}
}

extension SystemStatus {
	var environment: String {
		let system = switch (isLinux, isWindows, isOsx) {
		case (true, _, _): "Linux"
		case (_, true, _): "Windows"
		case (_, _, true): "macOS"
		default: "Unknown OS"
		}
		if isDocker == true { return system + " · Docker" }
		return isContainerized == true ? system + " · Container" : system
	}
}

extension HealthCheck {
	var linksToFolders: Bool {
		switch source {
		case "RootFolderCheck", "ImportListRootFolderCheck", "MovieCollectionRootFolderCheck",
			"DownloadClientRootFolderCheck", "MountCheck": true
		default: false
		}
	}
}
