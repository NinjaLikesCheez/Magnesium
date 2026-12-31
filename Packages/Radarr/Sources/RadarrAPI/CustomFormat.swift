import Foundation

package struct CustomFormat: Codable, Equatable, Identifiable, Sendable, CustomStringConvertible {
	package var description: String { "Custom format (redacted)" }
	package private(set) var id = 0
	package var name = ""
	package var includeWhenRenaming = false
	package var specifications: [TagCondition] = []
	private var extra: [String: FilterValue] = [:]

	package init() {}

	package init(from decoder: Decoder) throws {
		extra = try [String: FilterValue](from: decoder)
		if let identifier = extra.removeValue(forKey: "id") {
			guard case .integer(let value) = identifier else { throw RadarrError.invalidResponse }
			id = value
		}
		guard case .text(let title) = extra.removeValue(forKey: "name"),
			case .flag(let include) = extra.removeValue(forKey: "includeCustomFormatWhenRenaming"),
			let conditions = extra.removeValue(forKey: "specifications") else { throw RadarrError.invalidResponse }
		name = title
		includeWhenRenaming = include
		specifications = try JSONDecoder().decode([TagCondition].self, from: JSONEncoder().encode(conditions))
	}

	package func encode(to encoder: Encoder) throws {
		var object = extra
		if id != 0 { object["id"] = .integer(id) }
		object["name"] = .text(name)
		object["includeCustomFormatWhenRenaming"] = .flag(includeWhenRenaming)
		object["specifications"] = try JSONDecoder().decode(FilterValue.self, from: JSONEncoder().encode(specifications))
		try object.encode(to: encoder)
	}

	package static func importing(_ text: String) throws -> Self {
		guard text.utf8.count <= 1_048_576,
			var row = try? JSONDecoder().decode(Self.self, from: Data(text.utf8)), !row.specifications.isEmpty
		else { throw RadarrError.validation }
		row.id = 0
		for index in row.specifications.indices { row.specifications[index].expandImportedFields() }
		return row
	}

	package func exported() throws -> String {
		var copy = self
		copy.id = 0
		let encoder = JSONEncoder()
		encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
		guard let text = String(data: try encoder.encode(copy), encoding: .utf8) else { throw RadarrError.validation }
		return text
	}

	package var comparisonName: String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

	package var lossless: Bool { extra.isEmpty && specifications.allSatisfy(\.validFormatCondition) }

	func matches(_ other: Self) -> Bool {
		lossless && other.lossless && name == other.name && includeWhenRenaming == other.includeWhenRenaming
			&& specifications.elementsEqual(other.specifications) { $0.matchesFormat($1) }
	}
}

package enum FormatChange: Equatable, Sendable {
	case save(CustomFormat)
	case rename(Set<Int>, Bool)
	case delete(Set<Int>)

	package var ids: Set<Int> {
		switch self {
		case .save(let row): [row.id]
		case .rename(let ids, _), .delete(let ids): ids
		}
	}

	package func remaining(in catalog: FormatCatalog, createdID: Int?, reviewedProfiles: Set<Int>) -> Set<Int> {
		switch self {
		case .save(let draft):
			let target = draft.id == 0 ? createdID : draft.id
			guard let target, catalog.rows.contains(where: { $0.id == target && draft.matches($0) }) else { return ids }
			if draft.id == 0 {
				let verified = catalog.profiles.filter { profile in
					profile.formatItems.filter { $0.format == target }.map(\.score) == [0]
				}
				guard reviewedProfiles.isSubset(of: verified.map(\.id)) else { return ids }
			}
			return []
		case .rename(let ids, let include):
			return ids.subtracting(catalog.rows.filter { $0.includeWhenRenaming == include }.map(\.id))
		case .delete(let ids):
			let references = catalog.profiles.flatMap { $0.formatItems.map(\.format) }
			return ids.intersection(catalog.rows.map(\.id) + references)
		}
	}
}

package struct FormatCatalog: Equatable, Sendable {
	package struct Profile: Decodable, Equatable, Identifiable, Sendable {
		package struct Item: Decodable, Equatable, Sendable {
			package let format, score: Int
		}
		package let id: Int
		package let name: String
		package let minFormatScore, cutoffFormatScore, minUpgradeFormatScore: Int
		package let formatItems: [Item]

		func permitsDeletion(_ ids: Set<Int>) -> Bool {
			guard !formatItems.contains(where: { ids.contains($0.format) && $0.score != 0 }) else { return false }
			// QualityProfileService resets even an already empty profile on deletion.
			return formatItems.contains { !ids.contains($0.format) }
				|| (minFormatScore == 0 && cutoffFormatScore == 0 && minUpgradeFormatScore == 1)
		}
	}
	package let rows: [CustomFormat]
	package let schema: [TagCondition]
	package let profiles: [Profile]

	package func collision(_ draft: CustomFormat) -> Bool {
		rows.contains { $0.id != draft.id && $0.comparisonName == draft.comparisonName }
	}

	package func supports(_ condition: TagCondition) -> Bool {
		guard let template = schema.first(where: { $0.implementation == condition.implementation }) else { return false }
		let keys = condition.fields.map(\.key)
		return condition.validFormatCondition && !keys.contains("") && Set(keys).count == keys.count
			&& keys.sorted() == template.fields.map(\.key).sorted()
	}

	package func allows(_ change: FormatChange) -> Bool {
		let targets = rows.filter { change.ids.contains($0.id) }
		switch change {
		case .save(let draft):
			return draft.lossless && (draft.id == 0 || targets.first?.lossless == true)
				&& draft != targets.first && !draft.comparisonName.isEmpty
				&& !collision(draft) && !draft.specifications.isEmpty && draft.specifications.allSatisfy(supports)
		case .delete(let ids):
			return !ids.isEmpty && targets.count == ids.count && profiles.allSatisfy { $0.permitsDeletion(ids) }
		case .rename(let ids, let value):
			return targets.count == ids.count && targets.contains { $0.includeWhenRenaming != value }
		}
	}
}

extension RadarrClient {
	package func formatCatalog() async throws -> FormatCatalog {
		let rows: [CustomFormat] = try await get("customformat")
		let schema: [TagCondition] = try await get("customformat/schema")
		let profiles: [FormatCatalog.Profile] = try await get("qualityprofile")
		guard rows.allSatisfy({ validID($0.id) }), Set(rows.map(\.id)).count == rows.count,
			Set(schema.map(\.implementation)).count == schema.count, !schema.isEmpty,
			Set(profiles.map(\.id)).count == profiles.count, profiles.allSatisfy({ validID($0.id) })
		else { throw RadarrError.invalidResponse }
		return FormatCatalog(rows: rows.sorted { $0.id < $1.id }, schema: schema, profiles: profiles.sorted { $0.id < $1.id })
	}

	package func applyFormat(_ change: FormatChange, from catalog: FormatCatalog) async throws -> Int? {
		guard catalog.allows(change) else { throw RadarrError.validation }
		switch change {
		case .save(let row) where row.id == 0:
			let saved: CustomFormat = try await post("customformat", body: row, expectedStatus: 201)
			guard validID(saved.id), !catalog.rows.contains(where: { $0.id == saved.id }) else {
				throw RadarrWriteError.uncertain
			}
			return saved.id
		case .save(let row):
			let saved: CustomFormat = try await put("customformat/\(row.id)", body: row, expectedStatus: 202)
			guard saved.id == row.id else { throw RadarrWriteError.uncertain }
		case .rename(let ids, let include):
			struct Batch: Encodable, Sendable {
				let ids: [Int]
				let includeCustomFormatWhenRenaming: Bool
			}
			let body = Batch(ids: ids.sorted(), includeCustomFormatWhenRenaming: include)
			let _: [CustomFormat] = try await putBulk(.formats, body: body)
		case .delete(let ids): try await deleteFormats(ids)
		}
		return nil
	}
}
