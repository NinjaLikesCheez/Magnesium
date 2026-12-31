import Foundation

/// Radarr's CustomFilterResource.filters contains open-ended ExpandoObjects.
/// Retain the entire object, including unrecognized predicates and nested values.
package enum FilterValue: Codable, Equatable, Sendable, CustomStringConvertible {
	package var description: String { "Radarr value (redacted)" }
	case text(String), flag(Bool), integer(Int), number(Decimal), object([String: FilterValue]), list([FilterValue]), null

	package init(from decoder: Decoder) throws {
		let box = try decoder.singleValueContainer()
		if box.decodeNil() {
			self = .null
		} else if let value = try? box.decode(Bool.self) {
			self = .flag(value)
		} else if let value = try? box.decode(String.self) {
			self = .text(value)
		} else if let value = try? box.decode(Int.self) {
			self = .integer(value)
		} else if let value = try? box.decode(Decimal.self) {
			self = .number(value)
		} else if let value = try? box.decode([Self].self) {
			self = .list(value)
		} else {
			self = .object(try box.decode([String: Self].self))
		}
	}

	package func encode(to encoder: Encoder) throws {
		var box = encoder.singleValueContainer()
		switch self {
		case .text(let value): try box.encode(value)
		case .flag(let value): try box.encode(value)
		case .integer(let value): try box.encode(value)
		case .number(let value): try box.encode(value)
		case .object(let value): try box.encode(value)
		case .list(let value): try box.encode(value)
		case .null: try box.encodeNil()
		}
	}
}

public struct MovieRule: Codable, Equatable, Sendable {
	public enum Field: String, CaseIterable, Sendable {
		case monitored, isAvailable, title, originalTitle, year

		public var comparisons: [Comparison] {
			switch self {
			case .monitored, .isAvailable: [.equal, .notEqual]
			case .title, .originalTitle: [.contains, .notContains, .equal, .notEqual, .startsWith, .endsWith]
			case .year: [.equal, .notEqual, .greaterThan, .greaterThanOrEqual, .lessThan, .lessThanOrEqual]
			}
		}
	}

	public enum Comparison: String, Sendable {
		case equal, notEqual, contains, notContains, startsWith, endsWith
		case greaterThan, greaterThanOrEqual, lessThan, lessThanOrEqual
	}

	private let raw: FilterValue
	fileprivate init(raw: FilterValue) { self.raw = raw }
	public init(from decoder: Decoder) throws { raw = try FilterValue(from: decoder) }
	public func encode(to encoder: Encoder) throws { try raw.encode(to: encoder) }

	public init?(field: Field, comparison: Comparison, input: String) {
		guard field.comparisons.contains(comparison) else { return nil }
		let value: FilterValue
		switch field {
		case .monitored, .isAvailable:
			guard let flag = Bool(input) else { return nil }
			value = .flag(flag)
		case .year:
			guard let year = Int(input), (1...9999).contains(year) else { return nil }
			value = .integer(year)
		case .title, .originalTitle:
			guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
			value = .text(input)
		}
		raw = .object(["key": .text(field.rawValue), "type": .text(comparison.rawValue), "value": .list([value])])
	}

	/// A projection is safe only when rebuilding it preserves every key and value.
	public var parts: (field: Field, comparison: Comparison, input: String)? {
		guard case .object(let fields) = raw, case .text(let key) = fields["key"], let field = Field(rawValue: key),
			case .text(let type) = fields["type"], let comparison = Comparison(rawValue: type),
			case .list(let values) = fields["value"], let value = values.first else { return nil }
		let input: String
		switch value {
		case .flag(let flag): input = String(flag)
		case .integer(let year): input = String(year)
		case .text(let text): input = text
		default: return nil
		}
		guard Self(field: field, comparison: comparison, input: input) == self else { return nil }
		return (field, comparison, input)
	}
}

public struct MovieFilter: Identifiable, Equatable, Sendable {
	public let id: Int
	public let label: String
	public let filters: [MovieRule]
	fileprivate let extra: [String: FilterValue]
	public var supported: Bool { extra.isEmpty && !filters.isEmpty && filters.allSatisfy { $0.parts != nil } }
}

private struct FilterBody: Encodable, Sendable {
	let id: Int?
	let type = "movieIndex"
	let label: String
	let filters: [MovieRule]
}

private struct FilterResource: Decodable, Sendable {
	let fields: [String: FilterValue]
	init(from decoder: Decoder) throws { fields = try [String: FilterValue](from: decoder) }
	var isMovie: Bool { fields["type"] == .text("movieIndex") }
	var movieFilter: MovieFilter? {
		guard isMovie, case .integer(let id) = fields["id"], id > 0, Int32(exactly: id) != nil else { return nil }
		let extra = fields.filter { !["id", "type", "label", "filters"].contains($0.key) }
		let label = if case .text(let name) = fields["label"] { name } else { "" }
		let rules: [MovieRule] = if case .list(let rows) = fields["filters"] { rows.map(MovieRule.init(raw:)) } else { [] }
		return MovieFilter(id: id, label: label, filters: rules, extra: extra)
	}
}

extension RadarrClient {
	public func movieFilters() async throws -> [MovieFilter] {
		let resources: [FilterResource] = try await get("customfilter")
		var ids = Set<Int>()
		return try resources.filter(\.isMovie).map { resource in
			guard let filter = resource.movieFilter, ids.insert(filter.id).inserted else { throw RadarrError.invalidResponse }
			return filter
		}
	}

	public func saveMovieFilter(
		label: String, rules: [MovieRule], replacing original: MovieFilter?
	) async throws -> MovieFilter {
		guard original?.supported != false, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
			!rules.isEmpty, rules.allSatisfy({ $0.parts != nil }) else { throw RadarrError.validation }
		let body = FilterBody(id: original?.id, label: label, filters: rules)
		let response: FilterResource
		if let original {
			response = try await put("customfilter/\(original.id)", body: body)
		} else {
			response = try await post("customfilter", body: body)
		}
		guard let saved = response.movieFilter, saved.supported, original == nil || original?.id == saved.id,
			saved.label == label, saved.filters == rules else { throw RadarrWriteError.uncertain }
		return saved
	}

	public func deleteMovieFilter(_ filter: MovieFilter) async throws {
		try await delete("customfilter/\(filter.id)", expectedStatus: 200)
	}
}
