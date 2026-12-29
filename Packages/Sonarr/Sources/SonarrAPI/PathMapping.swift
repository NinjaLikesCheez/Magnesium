import Foundation

public struct PathMapping: Identifiable, Sendable, Codable, Equatable {
	public var id: Int?
	public var host = ""
	public var remotePath = ""
	public var localPath = ""
	public init() {}
	public var complete: Bool {
		[host, remotePath, localPath].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
	}
	public func example(_ root: String) -> String {
		let separator = root.contains("\\") ? "\\" : "/"
		return root + (root.hasSuffix(separator) ? "" : separator) + "Episode.mkv"
	}
	public func duplicate(in mappings: [Self]) -> Bool {
		mappings.contains {
			$0.id != id && $0.host.caseInsensitiveCompare(host) == .orderedSame && $0.remotePath == remotePath
		}
	}
}

extension Client {
	public func mappings() async throws -> [PathMapping] { try await decode(.getRemotePathMapping()) }
	public func knownHosts() async throws -> [String] {
		struct Field: Decodable {
			let name: String?; let value: String?
			enum CodingKeys: String, CodingKey { case name, value }
			init(from decoder: Decoder) throws {
				let values = try decoder.container(keyedBy: CodingKeys.self)
				name = try values.decodeIfPresent(String.self, forKey: .name)
				value = name == "host" ? try values.decodeIfPresent(String.self, forKey: .value) : nil
			}
		}
		struct Host: Decodable { let fields: [Field]? }
		let clients: [Host] = try await decode(.getDownloadClient())
		let hosts = clients.flatMap { $0.fields ?? [] }.compactMap(\.value)
		return Set(hosts.filter { !$0.isEmpty && HistoryEvent.safe($0) == $0 }).sorted()
	}
	public func saveMapping(_ item: PathMapping, original: PathMapping, delete: Bool) async throws {
		guard item.complete, item.id == original.id else { throw Failure.invalidResponse }
		let existing = try await mappings()
		if item.id != nil && !existing.contains(original) { throw ConfigError.outdated }
		if !delete && item.duplicate(in: existing) { throw Failure.validation([]) }
		if delete {
			guard let id = item.id else { throw Failure.invalidResponse }
			_ = try await send(.deleteRemotePathMappingById(id: id))
		} else {
			let body = try SonarrV3.RemotePathMappingResource(
				id: item.id.map(SonarrV3.integer), host: item.host, remotePath: item.remotePath, localPath: item.localPath)
			if let id = item.id {
				_ = try await bytes(.putRemotePathMappingById(id: id), body: body)
			} else {
				_ = try await bytes(.postRemotePathMapping(), body: body)
			}
		}
	}
}
