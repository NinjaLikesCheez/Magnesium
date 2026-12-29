import Foundation

public struct SizeBounds: Decodable, Sendable {
	public let min, max: Double
}

public struct QualityRange: Identifiable, Decodable, Sendable, Equatable {
	public let id, weight: Int
	public var title: String
	public var minSize, preferredSize, maxSize: Double?
	public func valid(_ limits: SizeBounds) -> Bool {
		let low = minSize ?? limits.min
		let high = maxSize ?? limits.max
		let preferred = preferredSize ?? limits.max
		return !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && low >= limits.min && low <= preferred
			&& preferred <= high && high <= limits.max
	}
	public func estimate(minutes: Int) -> Double? { preferredSize.map { $0 * Double(minutes) } }
}

public struct QualityCatalog: Sendable {
	public let rows: [QualityRange]
	public let bounds: SizeBounds
	private let original: Data
	public init(data: Data, bounds: SizeBounds) throws {
		self.bounds = bounds
		original = data
		rows = try JSONDecoder().decode([QualityRange].self, from: data).sorted { $0.weight < $1.weight }
	}
	public func payload(_ edits: [QualityRange]) throws -> Data {
		guard !edits.isEmpty, Set(edits.map(\.id)).count == edits.count,
			let all = try JSONSerialization.jsonObject(with: original) as? [[String: Any]]
		else { throw Failure.invalidResponse }
		let values = try edits.map { edit -> [String: Any] in
			guard edit.valid(bounds), var row = all.first(where: { $0["id"] as? Int == edit.id }) else {
				throw Failure.invalidResponse
			}
			row["title"] = edit.title
			row["minSize"] = edit.minSize
			row["preferredSize"] = edit.preferredSize
			row["maxSize"] = edit.maxSize
			return row
		}
		if values.count == 1 { return try JSONSerialization.data(withJSONObject: values[0]) }
		return try JSONSerialization.data(withJSONObject: values)
	}
}

extension Client {
	public func qualityCatalog() async throws -> QualityCatalog {
		let bounds: SizeBounds = try await decode(.getQualityDefinitionLimits())
		return try QualityCatalog(data: await bytes(.getQualityDefinition()), bounds: bounds)
	}
	public func saveQuality(_ edits: [QualityRange], from catalog: QualityCatalog) async throws {
		guard let first = edits.first else { throw Failure.invalidResponse }
		let fresh = try await qualityCatalog()
		for edit in edits {
			guard let before = catalog.rows.first(where: { $0.id == edit.id }), fresh.rows.contains(before) else {
				throw ConfigError.outdated
			}
		}
		let body = try fresh.payload(edits)
		if edits.count == 1 {
			_ = try await bytes(.putQualityDefinitionById(id: first.id), preserving: body)
		} else {
			_ = try await bytes(.putQualityDefinitionUpdate(), preserving: body)
		}
	}
}
