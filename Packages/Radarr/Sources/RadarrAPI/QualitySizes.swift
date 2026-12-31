import Foundation

package struct QualityDefinition: Codable, Equatable, Identifiable, Sendable {
	package struct Quality: Codable, Equatable, Sendable {
		package let id: Int32
		let name, source, modifier: String?
		let resolution: Int32?
	}

	package let id: Int
	package let title: String
	package let quality: Quality
	package let weight: Int32
	package var minSize, preferredSize, maxSize: Double?

	// Explicit null clears a previous cap; do not omit it like a partial update.
	package func encode(to encoder: any Encoder) throws {
		var values = encoder.container(keyedBy: CodingKeys.self)
		try values.encode(id, forKey: .id)
		try values.encode(title, forKey: .title)
		try values.encode(quality, forKey: .quality)
		try values.encode(weight, forKey: .weight)
		try values.encode(minSize, forKey: .minSize)
		try values.encode(preferredSize, forKey: .preferredSize)
		try values.encode(maxSize, forKey: .maxSize)
	}
}

package struct QualitySizesSnapshot: Equatable, Sendable {
	package struct Limits: Equatable, Decodable, Sendable {
		package let min, max: Int32

		package func allows(_ row: QualityDefinition) -> Bool {
			let lower = row.minSize ?? Double(min)
			let upper = row.maxSize == 0 ? Double(max) : (row.maxSize ?? Double(max))
			let target = row.preferredSize ?? upper
			return Double(min) <= lower && lower <= target && target <= upper && upper <= Double(max)
		}
	}
	package let limits: Limits
	package let rows: [QualityDefinition]

	package func changes(_ edited: [QualityDefinition]) throws -> [QualityDefinition] {
		guard edited.count == rows.count else { throw RadarrError.validation }
		return try zip(rows, edited).compactMap { original, update in
			guard original != update else { return nil }
			var row = original
			row.minSize = update.minSize
			row.preferredSize = update.preferredSize
			row.maxSize = update.maxSize
			guard row == update, limits.allows(row) else { throw RadarrError.validation }
			return row
		}
	}
}

extension RadarrClient {
	package func qualitySizes() async throws -> QualitySizesSnapshot {
		let limits: QualitySizesSnapshot.Limits = try await get("qualitydefinition/limits")
		let rows: [QualityDefinition] = try await get("qualitydefinition")
		guard limits.min >= 0, limits.max > limits.min,
			rows.allSatisfy({ validID($0.id) && $0.quality.id >= 0 && !$0.title.isEmpty }),
			Set(rows.map(\.id)).count == rows.count, Set(rows.map(\.quality.id)).count == rows.count
		else { throw RadarrError.invalidResponse }
		return QualitySizesSnapshot(limits: limits, rows: rows.sorted { ($0.weight, $0.id) < ($1.weight, $1.id) })
	}

	package func updateSizes(_ edited: [QualityDefinition], from snapshot: QualitySizesSnapshot) async throws {
		let batch = try snapshot.changes(edited)
		guard !batch.isEmpty else { throw RadarrError.validation }
		// UpdateMany returns All() from a five-second cache, not necessarily the new values.
		let _: [QualityDefinition] = try await putBulk(.qualitySizes, body: batch)
	}
}
