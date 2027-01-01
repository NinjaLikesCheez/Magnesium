import Foundation

package struct RemoteMapping: Codable, Sendable, Identifiable, Equatable, CustomStringConvertible {
	package var id: Int
	package var host: String
	package var remotePath: String
	package var localPath: String
	package var description: String { "RemoteMapping(redacted)" }

	package init(id: Int = 0, host: String = "", remotePath: String = "", localPath: String = "") {
		self.id = id
		self.host = host
		self.remotePath = remotePath
		self.localPath = localPath
	}

	package static func == (lhs: Self, rhs: Self) -> Bool {
		lhs.id == rhs.id && lhs.samePaths(as: rhs)
	}

	package func samePaths(as other: Self) -> Bool {
		host.utf8.elementsEqual(other.host.utf8) && remotePath.utf8.elementsEqual(other.remotePath.utf8)
			&& localPath.utf8.elementsEqual(other.localPath.utf8)
	}

	package var valid: Bool { Self.validHost(host) && Self.absolute(remotePath) && Self.absolute(localPath) }

	package static func validHost(_ host: String) -> Bool {
		!host.isEmpty && host.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
			&& !host.contains(where: { "@/?#\\".contains($0) }) && !host.contains("*")
	}

	private static func absolute(_ path: String) -> Bool {
		guard path == path.trimmingCharacters(in: .whitespacesAndNewlines),
			path.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
		let portable = path.replacingOccurrences(of: "\\", with: "/")
		let parts = portable.split(separator: "/")
		guard !parts.contains("."), !parts.contains("..") else { return false }
		if portable.hasPrefix("//") {
			guard path.hasPrefix("//") || path.hasPrefix(#"\\"#) else { return false }
			let share = portable.dropFirst(2).split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
			return share.count >= 2 && !share[0].isEmpty && !share[1].isEmpty && share[0] != "?"
		}
		if path.hasPrefix("/") { return true }
		return portable.first?.isASCII == true && portable.first?.isLetter == true
			&& portable.dropFirst().hasPrefix(":/") && !portable.dropFirst().hasPrefix("://")
	}

	package func hasClient(in hosts: [String]) -> Bool {
		hosts.contains { $0.caseInsensitiveCompare(host) == .orderedSame }
	}

	package func conflicts(with rows: [Self]) -> Bool {
		// Use portable components only for collision checking. Never rewrite a server path on the wire.
		func components(_ path: String) -> [Substring] {
			let portable = path.lowercased().replacingOccurrences(of: "\\", with: "/")
			let parts = portable.split(separator: "/")
			if portable.hasPrefix("//") { return ["//"] + parts }
			if portable.hasPrefix("/") { return ["/"] + parts }
			return parts
		}
		let proposed = components(remotePath)
		return rows.contains { row in
			guard row.id != id, hasClient(in: [row.host]) else { return false }
			let existing = components(row.remotePath)
			return proposed.starts(with: existing) || existing.starts(with: proposed)
		}
	}
}

extension RadarrClient {
	package func remoteMappings() async throws -> [RemoteMapping] {
		let rows: [RemoteMapping] = try await get("remotepathmapping")
		guard rows.allSatisfy({ validID($0.id) }), Set(rows.map(\.id)).count == rows.count else {
			throw RadarrError.invalidResponse
		}
		return rows.sorted { $0.host == $1.host ? $0.id < $1.id : $0.host < $1.host }
	}

	package func saveMapping(_ row: RemoteMapping) async throws -> RemoteMapping {
		guard row.valid else { throw RadarrError.validation }
		if row.id == 0 { return try await post("remotepathmapping", body: row) }
		guard validID(row.id) else { throw RadarrError.validation }
		return try await put("remotepathmapping/\(row.id)", body: row)
	}

	package func removeMapping(_ id: Int) async throws {
		guard validID(id) else { throw RadarrError.validation }
		try await delete("remotepathmapping/\(id)")
	}
}
