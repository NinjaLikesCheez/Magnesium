import Foundation

public struct SavedFilter: Codable, Identifiable, Sendable, Equatable {
	public var id: Int?
	public var type = "series"
	public var label = ""
	public var filters: [Wire] = []
	public init() {}
	public var valid: Bool {
		type == "series" && !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !filters.isEmpty
			&& filters.allSatisfy { SeriesRule($0).valid }
	}
	public func matches(_ item: Series) -> Bool { filters.allSatisfy { SeriesRule($0).matches(item) } }
}

public struct SeriesRule: Sendable {
	public static let fields = [
		"title", "path", "year", "tags", "status", "seriesType", "qualityProfileId", "monitored", "added", "nextAiring",
		"previousAiring",
	]
	public let raw: Wire
	public init(_ value: Wire) { raw = value }
	public var key: String { raw["key"].string }
	public var kind: String { raw["type"].string.isEmpty ? "equal" : raw["type"].string }
	public var date: Bool { ["added", "nextAiring", "previousAiring"].contains(key) }
	public var operators: [String] {
		let equal = ["equal", "notEqual"]
		if date { return ["lessThan", "greaterThan", "inLast", "notInLast", "inNext", "notInNext"] }
		switch key {
		case "tags": return ["contains", "notContains"]
		case "title", "path":
			return equal + ["contains", "notContains", "startsWith", "notStartsWith", "endsWith", "notEndsWith"]
		case "year": return equal + ["greaterThan", "greaterThanOrEqual", "lessThan", "lessThanOrEqual"]
		default: return equal
		}
	}
	public var values: [Wire] {
		if case .list(let items) = raw["value"] { return items }
		return [raw["value"]]
	}
	public var valid: Bool {
		Self.fields.contains(key) && operators.contains(kind) && !values.isEmpty && values.allSatisfy { validValue($0) }
	}
	private func validValue(_ value: Wire) -> Bool {
		if date { return boundary(value, at: Date()) != nil }
		switch key {
		case "tags", "qualityProfileId", "year":
			guard case .number = value else { return false }
			return (value.integer ?? 0) > 0
		case "monitored": return value == .flag(true) || value == .flag(false)
		default: return !value.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		}
	}
	public func matches(_ item: Series, now: Date = Date()) -> Bool {
		if kind == "notContains" || kind == "notEqual" { return values.allSatisfy { test(item, $0, now) } }
		return values.contains { test(item, $0, now) }
	}
	private func test(_ item: Series, _ value: Wire, _ now: Date) -> Bool {
		if date {
			let source = key == "added" ? item.added : (key == "nextAiring" ? item.nextAiring : item.previousAiring)
			guard let source, let actual = Self.parse(source), let limit = boundary(value, at: now) else { return false }
			switch kind {
			case "lessThan", "notInLast": return actual < limit
			case "greaterThan", "notInNext": return actual > limit
			case "inLast": return actual > limit && actual < now
			default: return actual > now && actual < limit
			}
		}
		if key == "tags" {
			guard let tags = item.tags, let id = value.integer else { return false }
			return tags.contains(id) != (kind == "notContains")
		}
		if key == "year" {
			guard let year = item.year, let wanted = value.integer else { return false }
			return compare(year, wanted)
		}
		let text: [String: String?] = [
			"status": item.status, "seriesType": item.seriesType, "title": item.title, "path": item.path,
			"qualityProfileId": item.qualityProfileId.map(String.init), "monitored": String(item.monitored),
		]
		guard let source = text[key] ?? nil else { return false }
		return check(source, value.string)
	}
	private func compare(_ number: Int, _ target: Int) -> Bool {
		switch kind {
		case "greaterThan": number > target
		case "greaterThanOrEqual": number >= target
		case "lessThan": number < target
		case "lessThanOrEqual": number <= target
		case "notEqual": number != target
		default: number == target
		}
	}
	private func check(_ actual: String, _ expected: String) -> Bool {
		let text = actual.lowercased()
		let pattern = expected.lowercased()
		switch kind {
		case "contains", "notContains": return text.contains(pattern) != (kind == "notContains")
		case "startsWith", "notStartsWith": return text.hasPrefix(pattern) != (kind == "notStartsWith")
		case "endsWith", "notEndsWith": return text.hasSuffix(pattern) != (kind == "notEndsWith")
		default: return (actual == expected) != (kind == "notEqual")
		}
	}
	private static func parse(_ text: String) -> Date? {
		if text.count == 10 {
			let pieces = text.split(separator: "-").compactMap { Int($0) }
			guard pieces.count == 3 else { return nil }
			let parts = DateComponents(year: pieces[0], month: pieces[1], day: pieces[2])
			guard parts.isValidDate(in: Calendar.current) else { return nil }
			return Calendar.current.date(from: parts)
		}
		return try? Date.ISO8601FormatStyle(includingFractionalSeconds: text.contains(".")).parse(text)
	}
	private func boundary(_ value: Wire, at now: Date) -> Date? {
		if kind == "lessThan" || kind == "greaterThan" { return Self.parse(value.string) }
		let units: [String: Calendar.Component] = [
			"seconds": .second, "minutes": .minute, "hours": .hour, "days": .day, "weeks": .weekOfYear, "months": .month,
		]
		guard let unit = units[value["time"].string], let amount = value["value"].integer, (1...1000000).contains(amount)
		else { return nil }
		return Calendar.current.date(byAdding: unit, value: kind.lowercased().hasSuffix("last") ? -amount : amount, to: now)
	}
}
extension Client {
	public func savedFilters() async throws -> [SavedFilter] {
		let rows: [SavedFilter] = try await decode(.getCustomFilter())
		return rows.filter { $0.type == "series" }
	}
	public func storeFilter(_ draft: SavedFilter, original: SavedFilter, remove: Bool) async throws {
		guard original.type == "series", original.id == draft.id else { throw Failure.invalidResponse }
		if !remove && !draft.valid { throw Failure.invalidResponse }
		if let id = original.id {
			guard try await savedFilters().contains(original) else { throw ConfigError.outdated }
			if remove { _ = try await send(.deleteCustomFilterById(id: id)); return }
		}
		guard !remove else { throw Failure.invalidResponse }
		let filters = try draft.filters.map { filter -> [String: Wire] in
			guard case .map(let fields) = filter else { throw Failure.invalidResponse }
			return fields
		}
		let body = try SonarrV3.CustomFilterResource(
			id: draft.id.map(SonarrV3.integer), type: draft.type, label: draft.label, filters: filters)
		if let id = draft.id {
			_ = try await bytes(.putCustomFilterById(id: id), body: body)
		} else {
			_ = try await bytes(.postCustomFilter(), body: body)
		}
	}
}
