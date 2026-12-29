import Foundation

extension HostStatus {
	public func supportsUpdates(_ mechanism: String) -> Bool {
		let package = packageUpdateMechanism?.lowercased() ?? ""
		return isDocker == false && ["", "builtin", "script"].contains(package)
			&& ["builtin", "script"].contains(mechanism.lowercased())
	}
}
public enum PowerAction: String, Identifiable, Sendable {
	case update, restart, shutdown
	public var id: String { rawValue }
}
extension Client {
	public func applyUpdate(_ target: String) async throws -> SonarrJob {
		let host = try await hostStatus()
		let config = try await settings(.host)
		guard host.supportsUpdates(config.values["updateMechanism"] ?? "") else { throw Failure.unsupported }
		let releases: [Wire] = try await decode(.getUpdate())
		guard let latest = releases.first(where: { $0["latest"].enabled && $0["installable"].enabled }),
			latest["version"].string == target, !target.isEmpty
		else { throw ConfigError.outdated }
		return try await submit(.installVersion)
	}
	public func power(_ action: PowerAction) async throws {
		guard action != .update else { throw Failure.invalidResponse }
		_ = try await send(action == .restart ? .postSystemRestart() : .postSystemShutdown())
	}
}
