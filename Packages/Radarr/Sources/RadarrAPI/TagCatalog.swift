import Foundation

package struct TagDetails: Decodable, Equatable, Sendable {
	package let id: Int
	package let label: String
	package let movieIds, indexerIds, downloadClientIds, autoTagIds: Set<Int>
	package let notificationIds, delayProfileIds, releaseProfileIds, importListIds: Set<Int>
}

package struct TagCatalog: Equatable, Sendable {
	package let tags: [MovieAddChoices.Tag]
	package let details: [TagDetails]
	package let rules: [TagRule]
	package let schema: [TagCondition]

	package func references(_ id: Int) -> TagDetails? {
		guard let tag = tags.first(where: { $0.id == id }) else { return nil }
		return details.first { $0.id == id && $0.label == tag.label }
	}

	package func ruleIDs(using id: Int) -> Set<Int> {
		let linked = rules.filter { rule in
			rule.tags.contains(id) || rule.specifications.contains { condition in
				condition.fields.contains { $0.kind == "movietag" && $0.integer == id }
			}
		}
		return Set(linked.map(\.id)).union(references(id)?.autoTagIds ?? [])
	}
}

package enum TagChange: Sendable {
	case tag(Int?, String), rule(TagRule), removeTag(Int), removeRule(Int)

	package var isCreation: Bool {
		switch self {
		case .tag(nil, _): true
		case .rule(let rule): rule.id == 0
		default: false
		}
	}

	package func matches(_ after: TagCatalog, before: TagCatalog, returnedID: Int?) -> Bool {
		switch self {
		case .removeTag(let id):
			return !after.tags.contains { $0.id == id } && !after.details.contains { $0.id == id }
		case .removeRule(let id): return !after.rules.contains { $0.id == id }
		case .tag(let id, let label):
			let matches = after.tags.filter { $0.label.lowercased() == label.lowercased() }
			guard matches.count == 1, matches.first?.label == label.lowercased() else { return false }
			guard let tag = matches.first, returnedID == nil || returnedID == tag.id else { return false }
			return id.map { $0 == tag.id } ?? !before.tags.contains { $0.id == tag.id }
		case .rule(var rule):
			let matches = after.rules.filter { $0.name.lowercased() == rule.name.lowercased() }
			guard matches.count == 1, let saved = matches.first,
				returnedID == nil || returnedID == saved.id else { return false }
			if rule.id == 0 {
				guard !before.rules.contains(where: { $0.id == saved.id }) else { return false }
				rule.id = saved.id
			}
			return saved == rule
		}
	}
}

extension RadarrClient {
	package func tagCatalog() async throws -> TagCatalog {
		async let tags: [MovieAddChoices.Tag] = get("tag")
		async let details: [TagDetails] = get("tag/detail")
		async let rules: [TagRule] = get("autotagging")
		async let schema: [TagCondition] = get("autotagging/schema")
		let catalog = try await TagCatalog(
			tags: tags.sorted { $0.id < $1.id }, details: details.sorted { $0.id < $1.id },
			rules: rules.sorted { $0.id < $1.id }, schema: schema)
		for ids in [catalog.tags.map(\.id), catalog.details.map(\.id), catalog.rules.map(\.id)] {
			guard ids.allSatisfy(validID), Set(ids).count == ids.count else { throw RadarrError.invalidResponse }
		}
		return catalog
	}

	// v6 OpenAPI says 200, but both tagged REST controllers use Created and Accepted.
	package func changeTag(_ change: TagChange) async throws -> Int? {
		switch change {
		case .tag(let id, let label):
			struct Body: Encodable { let id: Int?; let label: String }
			let body = Body(id: id, label: label.lowercased())
			let saved: MovieAddChoices.Tag
			if let id {
				guard validID(id) else { throw RadarrError.validation }
				saved = try await put("tag/\(id)", body: body, expectedStatus: 202)
			} else {
				saved = try await post("tag", body: body, expectedStatus: 201)
			}
			return saved.id
		case .rule(let rule):
			let saved: TagRule
			if rule.id == 0 {
				saved = try await post("autotagging", body: rule, expectedStatus: 201)
			} else {
				guard validID(rule.id) else { throw RadarrError.validation }
				saved = try await put("autotagging/\(rule.id)", body: rule, expectedStatus: 202)
			}
			return saved.id
		case .removeTag(let id):
			guard validID(id) else { throw RadarrError.validation }
			try await delete("tag/\(id)", expectedStatus: 200)
		case .removeRule(let id):
			guard validID(id) else { throw RadarrError.validation }
			try await delete("autotagging/\(id)", expectedStatus: 200)
		}
		return nil
	}
}
