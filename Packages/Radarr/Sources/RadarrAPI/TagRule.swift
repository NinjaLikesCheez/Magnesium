import Foundation

package struct TagRule: Identifiable, Codable, Equatable, Sendable {
	package var id = 0
	package var name = ""
	package var tags: Set<Int> = []
	package var removeTagsAutomatically = false
	package var specifications: [TagCondition] = []

	package init() {}

	package func isValid(available: Set<Int>) -> Bool {
		!name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !tags.isEmpty && tags.isSubset(of: available)
			&& !specifications.isEmpty && specifications.allSatisfy { condition in
				!condition.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !condition.implementation.isEmpty
					&& condition.fields.allSatisfy { $0.kind != "movietag" || available.contains($0.integer) }
			}
	}
}

private extension Dictionary where Key == String, Value == FilterValue {
	func text(_ key: String) -> String? {
		guard case .text(let value) = self[key] else { return nil }
		return value
	}
}

/// Patch only edited keys. Future specification attributes and field metadata round-trip unchanged.
package struct TagCondition: Codable, Equatable, Sendable {
	// Editor identity is neither wire data nor part of snapshot equality.
	package private(set) var editorID = UUID()
	package static func == (lhs: Self, rhs: Self) -> Bool {
		lhs.properties == rhs.properties && lhs.fields == rhs.fields
	}

	private var properties: [String: FilterValue]
	package var fields: [TagField]

	package init(from decoder: Decoder) throws {
		properties = try [String: FilterValue](from: decoder)
		if case .list(let values) = properties["fields"] {
			fields = try values.map { value in
				guard case .object(let object) = value else { throw RadarrError.invalidResponse }
				return TagField(properties: object)
			}
			properties["fields"] = .list([])
		} else {
			fields = []
		}
	}

	package func encode(to encoder: Encoder) throws {
		var object = properties
		if case .list = object["fields"] { object["fields"] = .list(fields.map { .object($0.properties) }) }
		try object.encode(to: encoder)
	}

	package var implementation: String { properties.text("implementation") ?? "" }
	package var validFormatCondition: Bool {
		guard case .list = properties["fields"], case .flag = properties["negate"],
			case .flag = properties["required"], let name = properties.text("name") else { return false }
		let keys: Set<String> = ["id", "name", "implementation", "implementationName", "infoLink", "required", "negate"]
		return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !implementation.isEmpty
			&& properties.allSatisfy { key, value in
				key == "fields" || (key == "presets" && (value == .null || value == .list([])))
					|| (keys.contains(key) && value.formatScalar)
			} && fields.allSatisfy(\.validFormatField)
	}

	// The v6/v7 web exporter replaces the API field array with a name-to-value object.
	mutating func expandImportedFields() {
		guard case .object(let values) = properties["fields"] else { return }
		fields = values.sorted { $0.key < $1.key }.map { key, value in
			TagField(properties: ["name": .text(key), "value": value])
		}
		properties["fields"] = .list([])
	}

	func matchesFormat(_ other: Self) -> Bool {
		name == other.name && implementation == other.implementation && required == other.required && negate == other.negate
			&& fields.sorted { $0.key < $1.key }.elementsEqual(other.fields.sorted { $0.key < $1.key }) {
				$0.key == $1.key && $0.hasSameValue(as: $1)
			}
	}
	package var formatTemplate: Self {
		var copy = template
		copy.editorID = UUID()
		copy.properties["presets"] = nil
		return copy
	}
	package var title: String { properties.text("implementationName") ?? implementation }
	package var name: String {
		get { properties.text("name") ?? title }
		set { properties["name"] = .text(newValue) }
	}
	package var required: Bool {
		get { properties["required"] == .flag(true) }
		set { properties["required"] = .flag(newValue) }
	}
	package var negate: Bool {
		get { properties["negate"] == .flag(true) }
		set { properties["negate"] = .flag(newValue) }
	}

	package var template: Self {
		var copy = self
		copy.name = title
		copy.required = required
		copy.negate = negate
		return copy
	}
}

private extension FilterValue {
	var formatScalar: Bool {
		switch self {
		case .list, .object: false
		default: true
		}
	}
}

private extension TagField {
	// Radarr builds Field and SelectOption metadata afresh. Don't silently discard extensions.
	var validFormatField: Bool {
		let keys: Set<String> = [
			"name", "order", "label", "unit", "helpText", "helpTextWarning", "helpLink", "type", "advanced",
			"selectOptionsProviderAction", "section", "hidden", "privacy", "placeholder", "isFloat",
		]
		let optionKeys: Set<String> = ["value", "name", "order", "hint", "dividerAfter"]
		return properties.allSatisfy { key, item in
			if key == "value" {
				if case .list(let values) = item { return values.allSatisfy(\.formatScalar) }
				return item.formatScalar
			}
			guard key == "selectOptions" else { return keys.contains(key) && item.formatScalar }
			guard case .list(let options) = item else { return item == .null }
			return options.allSatisfy { option in
				guard case .object(let values) = option else { return false }
				return values.allSatisfy { optionKeys.contains($0.key) && $0.value.formatScalar }
			}
		}
	}
}

package struct TagField: Equatable, Sendable {
	fileprivate var properties: [String: FilterValue]

	package static func == (lhs: Self, rhs: Self) -> Bool {
		lhs.properties == rhs.properties && lhs.hasSameValue(as: rhs)
	}

	fileprivate func hasSameValue(as other: Self) -> Bool {
		Self.sameWireValue(properties["value"], other.properties["value"])
	}

	// Canonically equivalent strings can represent different regex patterns on the server.
	private static func sameWireValue(_ lhs: FilterValue?, _ rhs: FilterValue?) -> Bool {
		switch (lhs, rhs) {
		case (.text(let left), .text(let right)):
			return left.utf8.elementsEqual(right.utf8)
		case (.list(let left), .list(let right)):
			return left.elementsEqual(right) { sameWireValue($0, $1) }
		case (.object(let left), .object(let right)):
			return left.count == right.count && left.allSatisfy { sameWireValue($0.value, right[$0.key]) }
		default: return lhs == rhs
		}
	}

	package var key: String { properties.text("name") ?? "" }
	package var value: FilterValue? {
		get { properties["value"] }
		set { properties["value"] = newValue }
	}
	package var title: String { properties.text("label") ?? properties.text("name") ?? "Value" }
	package var kind: String { properties.text("type")?.lowercased() ?? "" }
	package var integer: Int {
		get {
			guard case .integer(let value) = properties["value"] else { return 0 }
			return value
		}
		set { properties["value"] = .integer(newValue) }
	}
	package var terms: [String] {
		get {
			guard case .list(let values) = properties["value"] else { return [] }
			return values.compactMap { if case .text(let term) = $0 { return term } else { return nil } }
		}
		set { properties["value"] = .list(newValue.map(FilterValue.text)) }
	}
	package var options: [Int: String] {
		guard case .list(let values) = properties["selectOptions"] else { return [:] }
		var result: [Int: String] = [:]
		for case .object(let item) in values {
			if case .integer(let key) = item["value"] { result[key] = item.text("name") }
		}
		return result
	}
	package var supported: Bool {
		switch kind {
		case "number", "movietag":
			if case .integer = properties["value"] { return true }
			return properties["value"] == nil || properties["value"] == .null
		case "select":
			guard case .integer = properties["value"] else { return false }
			return options[integer] != nil
		case "tag":
			guard case .list(let values) = properties["value"] else {
				return properties["value"] == nil || properties["value"] == .null
			}
			return values.allSatisfy { if case .text = $0 { return true } else { return false } }
		default: return false
		}
	}
}
