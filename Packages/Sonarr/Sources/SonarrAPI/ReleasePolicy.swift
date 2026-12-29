import Foundation

public struct ReleasePolicy: Codable, Identifiable, Equatable, Sendable {
	public var id: Int?
	public var name: String?
	public var enabled = true
	public var required: [String] = []
	public var ignored: [String] = []
	public var indexerId = 0
	public var tags = Set<Int>()
	public init() {}
	public var valid: Bool {
		let terms = required + ignored
		return !terms.isEmpty && terms.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
	}
	public var copy: Self {
		var result = self
		result.id = nil
		result.name = (name ?? "Profile") + " copy"
		result.enabled = false
		return result
	}
}

extension Client {
	public func releasePolicies() async throws -> [ReleasePolicy] { try await get("releaseprofile") }
	public func changePolicy(_ edit: ReleasePolicy, original: ReleasePolicy, delete: Bool) async throws {
		guard edit.id == original.id else { throw Failure.invalidResponse }
		if let id = edit.id {
			guard try await releasePolicies().contains(original) else { throw ConfigError.outdated }
			if delete { _ = try await fetch("releaseprofile/\(id)", method: "DELETE"); return }
		}
		guard !delete, edit.valid else { throw Failure.invalidResponse }
		let path = edit.id.map { "releaseprofile/\($0)" } ?? "releaseprofile"
		_ = try await fetch(path, method: edit.id == nil ? "POST" : "PUT", body: JSONEncoder().encode(edit))
	}
}
