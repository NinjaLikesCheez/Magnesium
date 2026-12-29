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
	public func releasePolicies() async throws -> [ReleasePolicy] { try await decode(.getReleaseProfile()) }
	public func changePolicy(_ edit: ReleasePolicy, original: ReleasePolicy, delete: Bool) async throws {
		guard edit.id == original.id else { throw Failure.invalidResponse }
		if let id = edit.id {
			guard try await releasePolicies().contains(original) else { throw ConfigError.outdated }
			if delete { _ = try await send(.deleteReleaseProfileById(id: id)); return }
		}
		guard !delete, edit.valid else { throw Failure.invalidResponse }
		let body = try SonarrV3.ReleaseProfileResource(
			id: edit.id.map(SonarrV3.integer), name: edit.name, enabled: edit.enabled,
			required: .list(edit.required.map(Wire.text)), ignored: .list(edit.ignored.map(Wire.text)),
			indexerId: SonarrV3.integer(edit.indexerId), tags: Set(edit.tags.map(SonarrV3.integer)))
		if let id = edit.id {
			_ = try await bytes(.putReleaseProfileById(id: id), body: body)
		} else {
			_ = try await bytes(.postReleaseProfile(), body: body)
		}
	}
}
