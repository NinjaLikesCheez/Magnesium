import Foundation

public struct RemotePath: Decodable, Identifiable, Sendable {
	public let path: String
	public let name: String?
	public var id: String { path }
}

public struct DirectoryListing: Decodable, Sendable {
	public let parent: String?
	public let directories: [RemotePath]
}

extension RootFolder {
	public func contains(_ series: Series) -> Bool {
		guard var location = series.path, !path.isEmpty else { return false }
		let windows = path.contains("\\")
		let separator = windows ? "\\" : "/"
		var root = path
		if windows {
			location = location.replacingOccurrences(of: "/", with: "\\").lowercased()
			root = root.lowercased()
		}
		return location == root || location.hasPrefix(root.hasSuffix(separator) ? root : root + separator)
	}
}

extension Client {
	public func folders(_ path: String) async throws -> DirectoryListing {
		try await decode(.getFileSystem(path: path, allowFoldersWithoutTrailingSlashes: true))
	}
	public func isFolder(_ path: String) async throws -> Bool {
		struct Kind: Decodable, Sendable { let type: String }
		let item: Kind = try await decode(.getFileSystemType(path: path))
		return item.type == "folder"
	}
	public func mediaFiles(_ path: String) async throws -> [RemotePath] {
		try await decode(.getFileSystemMediaFiles(path: path))
	}
	public func registerRoot(_ path: String) async throws {
		guard !path.isEmpty else { throw Failure.path }
		_ = try await bytes(.postRootFolder(), body: .init(path: path))
	}
	public func unregisterRoot(_ id: Int) async throws {
		_ = try await bytes(.deleteRootFolderById(id: id))
	}
}
