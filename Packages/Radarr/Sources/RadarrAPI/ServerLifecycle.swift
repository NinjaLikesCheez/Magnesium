import Foundation

package struct ServerLifecycle: Sendable, Equatable {
	package let version: String
	package let started: Date?
	package let container: Bool
	package let builtIn: Bool

	fileprivate struct Status: Decodable {
		let appName, version: String
		let startTime, packageUpdateMechanism: String?
		let isDocker, isContainerized: Bool?
	}

	fileprivate init(_ status: Status) throws {
		guard status.appName == "Radarr", Self.components(status.version) != nil else {
			throw RadarrError.invalidResponse
		}
		version = status.version
		started = status.startTime.flatMap {
			try? Date.ISO8601FormatStyle(includingFractionalSeconds: $0.contains(".")).parse($0)
		}
		container = status.isDocker == true || status.isContainerized == true || status.packageUpdateMechanism == "docker"
		builtIn = !container && status.isDocker == false && status.packageUpdateMechanism == "builtIn"
	}

	private static func components(_ version: String) -> [Int32]? {
		let parts = version.split(separator: ".", omittingEmptySubsequences: false)
		guard parts.count == 4, parts.first == "6" || parts.first == "7",
			parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
		let numbers = parts.compactMap { Int32($0) }
		return numbers.count == 4 ? numbers : nil
	}

	// The server chooses the package. Never opt into a major upgrade implicitly.
	package func supports(_ target: String) -> Bool {
		guard builtIn, let current = Self.components(version), let next = Self.components(target) else { return false }
		return current.first == next.first && current.lexicographicallyPrecedes(next)
	}
}

package struct ServerLifecycleUpdate: Decodable, Sendable, Identifiable {
	package let version: String
	package let releaseDate, installedOn: String?
	package let latest, installed, installable: Bool
	package var id: String { version }
}

extension RadarrClient {
	package func lifecycle() async throws -> ServerLifecycle {
		try await ServerLifecycle(get("system/status"))
	}

	package func builtInUpdater() async throws -> Bool {
		// Deliberately discard the rest of the host config, including its credentials.
		struct Config: Decodable { let updateMechanism: String }
		let config: Config = try await get("config/host")
		return config.updateMechanism == "builtIn"
	}

	package func updateHistory() async throws -> [ServerLifecycleUpdate] {
		let history: [ServerLifecycleUpdate] = try await get("update")
		guard Set(history.map(\.version)).count == history.count, history.filter(\.latest).count <= 1 else {
			throw RadarrError.invalidResponse
		}
		return history
	}
}
