import Foundation

struct StreamKey: CodingKey {
	let stringValue: String
	var intValue: Int? { nil }

	init(_ value: String) { stringValue = value }
	init(stringValue: String) { self.init(stringValue) }
	init?(intValue: Int) { nil }
}

/// Tautulli mixes JSON numbers and strings, and uses empty strings for absent values.
struct StreamFields: ExpressibleByDictionaryLiteral {
	private let values: KeyedDecodingContainer<StreamKey>?
	private let demo: [String: String]

	init(_ decoder: Decoder) throws {
		values = try decoder.container(keyedBy: StreamKey.self)
		demo = [:]
	}

	init(dictionaryLiteral elements: (String, String)...) {
		values = nil
		demo = Dictionary(uniqueKeysWithValues: elements)
	}

	subscript(name: String) -> String? {
		guard let values else { return demo[name] }
		let key = StreamKey(name)
		if let text = try? values.decode(String.self, forKey: key) {
			let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
			return trimmed.isEmpty ? nil : trimmed
		}
		if let number = try? values.decode(Int.self, forKey: key) { return String(number) }
		if let number = try? values.decode(Double.self, forKey: key) { return String(number) }
		return nil
	}

	func integer(_ name: String) -> Int? {
		guard let value = self[name].flatMap(Int.init), value >= 0 else { return nil }
		return value
	}

	func flag(_ name: String) -> Bool? {
		if let flag = try? values?.decode(Bool.self, forKey: StreamKey(name)) { return flag }
		switch self[name]?.lowercased() {
		case "true", "1": return true
		case "false", "0": return false
		default: return nil
		}
	}
}
