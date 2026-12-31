import Foundation

package struct RootFolder: Decodable, Identifiable, Sendable {
	package struct Unmapped: Decodable, Sendable {
		package let name: String?
		package let path: String?
		package let relativePath: String?
	}

	package let id: Int
	package let path: String
	package let accessible: Bool
	package let freeSpace: Int64?
	package let unmappedFolders: [Unmapped]?

	fileprivate var valid: Bool { id > 0 && Int32(exactly: id) != nil && !path.isEmpty }
}

package struct DirectoryListing: Sendable {
	package struct Entry: Identifiable, Sendable {
		package var id: Data { Data(path.utf8) }
		package let name: String?
		package let path: String
	}

	package let parent: String?
	package let directories: [Entry]
}

private struct FileSystemResult: Decodable {
	struct Entity: Decodable {
		let name: String?
		let type: String
		let path: String?
	}
	let parent: String?
	let directories: [Entity]?
}

extension RadarrClient {
	package func folders(at path: String) async throws -> DirectoryListing {
		let result: FileSystemResult = try await get(
			"filesystem",
			query: [
				URLQueryItem(name: "path", value: path), URLQueryItem(name: "includeFiles", value: "false"),
				URLQueryItem(name: "allowFoldersWithoutTrailingSlashes", value: "true"),
			])
		var seen = Set<Data>()
		let folders = (result.directories ?? []).compactMap { item -> DirectoryListing.Entry? in
			guard item.type == "drive" || item.type == "folder", let path = item.path, !path.isEmpty,
				seen.insert(Data(path.utf8)).inserted
			else { return nil }
			return .init(name: item.name, path: path)
		}
		return DirectoryListing(parent: result.parent, directories: folders)
	}

	package func rootFolders() async throws -> [RootFolder] {
		let roots: [RootFolder] = try await get("rootfolder")
		guard roots.allSatisfy(\.valid), Set(roots.map(\.id)).count == roots.count else {
			throw RadarrError.invalidResponse
		}
		return roots
	}

	/// The type endpoint also reports nonexistent paths as folders. Only POST validates writability.
	package func checkFolder(path: String) async throws {
		struct Entity: Decodable { let type: String }
		let entity: Entity = try await get("filesystem/type", query: [URLQueryItem(name: "path", value: path)])
		guard entity.type == "folder" || entity.type == "drive" else { throw RadarrError.validation }
	}

	package func addRootFolder(path: String) async throws -> RootFolder {
		guard path.contains(where: { !$0.isWhitespace }), !path.utf8.contains(0) else { throw RadarrError.validation }
		let root: RootFolder
		do {
			root = try await post("rootfolder", body: ["path": path])
		} catch RadarrError.http(404) {
			// Radarr can fail to retrieve the new root after inserting it.
			throw RadarrWriteError.uncertain
		}
		guard root.valid else { throw RadarrWriteError.uncertain }
		return root
	}

	package func removeRootFolder(id: Int) async throws {
		guard id > 0, Int32(exactly: id) != nil else { throw RadarrError.validation }
		try await delete("rootfolder/\(id)")
	}
}
